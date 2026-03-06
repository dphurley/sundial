import Cocoa
import SwiftUI
import MetalKit

// MARK: - Hardware Brightness (private DisplayServices API)

enum DisplayBrightness {
    private static let handle = dlopen(
        "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices",
        RTLD_NOW
    )

    private static let _get: @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32 = {
        let sym = dlsym(handle, "DisplayServicesGetBrightness")!
        return unsafeBitCast(sym, to: (@convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32).self)
    }()

    private static let _set: @convention(c) (UInt32, Float) -> Int32 = {
        let sym = dlsym(handle, "DisplayServicesSetBrightness")!
        return unsafeBitCast(sym, to: (@convention(c) (UInt32, Float) -> Int32).self)
    }()

    static func get() -> Float {
        var value: Float = 0
        _ = _get(CGMainDisplayID(), &value)
        return value
    }

    static func set(_ value: Float) {
        _ = _set(CGMainDisplayID(), value)
    }
}

// MARK: - EDR Metal Overlay

class EDROverlayView: MTKView, MTKViewDelegate {
    private let edrColorSpace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
    private var commandQueue: MTLCommandQueue?
    private var ciContext: CIContext?
    private var overlayImage: CIImage?

    var multiplier: CGFloat = 1.0 {
        didSet { rebuildImage() }
    }

    init(frame: CGRect) {
        super.init(frame: frame, device: MTLCreateSystemDefaultDevice())
        guard let device = self.device,
              let queue = device.makeCommandQueue() else { return }

        self.commandQueue = queue
        self.ciContext = CIContext(mtlCommandQueue: queue, options: [
            .workingColorSpace: edrColorSpace as Any,
            .workingFormat: CIFormat.RGBAf,
        ])

        self.delegate = self
        self.framebufferOnly = false
        self.preferredFramesPerSecond = 3
        self.colorPixelFormat = .rgba16Float
        self.colorspace = edrColorSpace

        if let layer = self.layer as? CAMetalLayer {
            layer.wantsExtendedDynamicRangeContent = true
            layer.isOpaque = false
            layer.compositingFilter = "multiplyBlendMode"
        }

        rebuildImage()
    }

    required init(coder: NSCoder) { fatalError() }

    private func rebuildImage() {
        guard let cs = edrColorSpace,
              let color = CIColor(red: multiplier, green: multiplier, blue: multiplier,
                                  alpha: 1.0, colorSpace: cs) else { return }
        self.overlayImage = CIImage(color: color)
    }

    func draw(in view: MTKView) {
        guard let image = overlayImage, let cs = edrColorSpace,
              let queue = commandQueue, let ctx = ciContext,
              let buf = queue.makeCommandBuffer(),
              let drawable = currentDrawable else { return }
        ctx.render(image, to: drawable.texture, commandBuffer: buf,
                   bounds: CGRect(origin: .zero, size: drawableSize), colorSpace: cs)
        buf.present(drawable)
        buf.commit()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
}

// MARK: - Overlay Window Manager

class OverlayManager {
    static let shared = OverlayManager()

    private var window: NSWindow?
    private var metalView: EDROverlayView?
    private var idleTimer: Timer?

    var isActive: Bool { window != nil }

    var multiplier: CGFloat = 1.0 {
        didSet {
            metalView?.multiplier = multiplier
            boostFrameRate()
        }
    }

    private func boostFrameRate() {
        metalView?.preferredFramesPerSecond = 60
        idleTimer?.invalidate()
        idleTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
            self?.metalView?.preferredFramesPerSecond = 3
        }
    }

    func activate() {
        guard window == nil, let screen = NSScreen.main else { return }

        let w = NSWindow(contentRect: screen.frame, styleMask: [.borderless],
                         backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.ignoresMouseEvents = true
        w.level = .screenSaver
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        w.hidesOnDeactivate = false

        let mv = EDROverlayView(frame: w.contentView!.bounds)
        mv.autoresizingMask = [.width, .height]
        mv.multiplier = multiplier
        w.contentView!.addSubview(mv)
        w.orderFrontRegardless()

        self.window = w
        self.metalView = mv

        NotificationCenter.default.addObserver(
            self, selector: #selector(screenChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    func deactivate() {
        NotificationCenter.default.removeObserver(self,
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        idleTimer?.invalidate()
        window?.orderOut(nil)
        window = nil
        metalView = nil
    }

    @objc private func screenChanged() {
        guard let screen = NSScreen.main else { return }
        window?.setFrame(screen.frame, display: true)
    }
}

// MARK: - Unified Brightness Controller

class BrightnessController: ObservableObject {
    static let shared = BrightnessController()

    /// Unified brightness: 0.0–1.0 is hardware, 1.0–maxBrightness is EDR overlay
    @Published var brightness: CGFloat = 0.5

    /// Hardware brightness saved before entering XDR mode, restored on quit
    var preXDRBrightness: CGFloat?

    /// Accessible from the C event tap callback
    var eventTap: CFMachPort?

    var maxBrightness: CGFloat {
        // Use potential headroom (what the display can do), not current (which requires an active EDR layer)
        // Cap at 2.0 — beyond that isn't useful and risks discomfort
        let potential = NSScreen.main?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1.0
        return max(potential, 1.0)
    }

    private let step: CGFloat = 1.0 / 16.0

    private init() {
        brightness = CGFloat(DisplayBrightness.get())
    }

    func set(_ value: CGFloat) {
        brightness = min(max(value, 0.0), maxBrightness)
        apply()
    }

    func stepUp() { set(brightness + step) }
    func stepDown() { set(brightness - step) }

    private func apply() {
        if brightness <= 1.0 {
            // Hardware brightness only — deactivate overlay if needed
            DisplayBrightness.set(Float(brightness))
            if OverlayManager.shared.isActive {
                OverlayManager.shared.deactivate()
                preXDRBrightness = nil
            }
        } else {
            // Save hardware brightness before we max it out for XDR
            if preXDRBrightness == nil {
                preXDRBrightness = CGFloat(DisplayBrightness.get())
            }
            // Hardware maxed out, EDR overlay handles the rest
            DisplayBrightness.set(1.0)
            OverlayManager.shared.multiplier = brightness
            if !OverlayManager.shared.isActive {
                OverlayManager.shared.activate()
            }
        }
    }

    // MARK: - Keyboard Brightness Key Integration

    func setupEventTap() {
        // NX_SYSDEFINED = 14 — this is how media/special keys are delivered
        let eventMask: CGEventMask = (1 << 14)

        // Try creating the tap directly — returns nil if accessibility isn't granted
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: brightnessKeyCallback,
            userInfo: nil
        ) else {
            // No accessibility access — prompt user to grant it
            DispatchQueue.main.async {
                let alert = NSAlert()
                alert.messageText = "Accessibility Access Needed"
                alert.informativeText = "sundial. needs Accessibility access to use brightness keys beyond the normal range.\n\nGrant access in System Settings → Privacy & Security → Accessibility, then relaunch."
                alert.addButton(withTitle: "Open Settings")
                alert.addButton(withTitle: "Skip")
                if alert.runModal() == .alertFirstButtonReturn {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            return
        }

        self.eventTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }
}

// C-compatible event tap callback (can't capture context — uses singleton)
private func brightnessKeyCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    // Re-enable if the system disabled the tap
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let tap = BrightnessController.shared.eventTap {
            CGEvent.tapEnable(tap: tap, enable: true)
        }
        return Unmanaged.passRetained(event)
    }

    // Filter to NX_SYSDEFINED media key events (subtype 8)
    guard type.rawValue == 14,
          let nsEvent = NSEvent(cgEvent: event),
          nsEvent.subtype.rawValue == 8 else {
        return Unmanaged.passRetained(event)
    }

    let keyCode = Int32((nsEvent.data1 & 0xFFFF0000) >> 16)
    let keyFlags = nsEvent.data1 & 0x0000FFFF
    let keyState = (keyFlags & 0xFF00) >> 8
    let isDown = keyState == 0x0A

    // NX_KEYTYPE_BRIGHTNESS_UP = 2, NX_KEYTYPE_BRIGHTNESS_DOWN = 3
    if isDown && (keyCode == 2 || keyCode == 3) {
        DispatchQueue.main.async {
            if keyCode == 2 {
                BrightnessController.shared.stepUp()
            } else {
                BrightnessController.shared.stepDown()
            }
        }
        return nil // consume the event — we handle it
    }

    return Unmanaged.passRetained(event)
}

// MARK: - UI

struct BrightnessView: View {
    @ObservedObject private var controller = BrightnessController.shared

    var percentage: Int { Int(round(controller.brightness * 100)) }
    var maxPercentage: Int { Int(round(controller.maxBrightness * 100)) }
    var isXDR: Bool { controller.brightness > 1.0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Brightness")
                    .font(.headline)
                Spacer()
                Text("\(percentage)%")
                    .font(.system(.headline, design: .monospaced))
                if isXDR {
                    Text("XDR")
                        .font(.caption)
                        .fontWeight(.medium)
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "sun.min")
                    .foregroundStyle(.secondary)

                Slider(
                    value: Binding(
                        get: { controller.brightness },
                        set: { controller.set($0) }
                    ),
                    in: 0.0...controller.maxBrightness,
                    step: 0.01
                )

                Image(systemName: "sun.max.fill")
                    .foregroundStyle(.yellow)
            }

            HStack {
                Text("Max: \(maxPercentage)%")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Quit") {
                    OverlayManager.shared.deactivate()
                    NSApp.terminate(nil)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .font(.caption)
            }
        }
        .padding(16)
        .frame(width: 300)
    }
}

// MARK: - App Delegate

class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = statusItem.button {
            button.image = NSImage(
                systemSymbolName: "sun.max.fill",
                accessibilityDescription: "sundial."
            )
            button.action = #selector(togglePopover)
            button.target = self
        }

        popover = NSPopover()
        popover.contentSize = NSSize(width: 300, height: 100)
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: BrightnessView())

        BrightnessController.shared.setupEventTap()
    }

    func applicationWillTerminate(_ notification: Notification) {
        OverlayManager.shared.deactivate()
        // If we were in XDR mode, restore the brightness from before we maxed hardware
        if let restore = BrightnessController.shared.preXDRBrightness {
            DisplayBrightness.set(Float(restore))
        }
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

// MARK: - Entry Point

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
