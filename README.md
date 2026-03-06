# sundial.

A tiny macOS menu bar app that pushes your MacBook Pro's XDR display beyond its default brightness limit.

Uses Metal EDR (Extended Dynamic Range) overlays to boost brightness past the normal SDR cap — the same luminance range your display hits when playing HDR video, now available all the time.

## Requirements

- Apple Silicon Mac with an XDR display (MacBook Pro 14"/16", Pro Display XDR)
- macOS 14 (Sonoma) or later
- Accessibility access (optional, for brightness key integration)

## Install

Download `SunDial.app.zip` from the [latest release](../../releases/latest), unzip, and move to `/Applications`.

Or build from source:

```sh
make
make install  # copies to /Applications
```

## How it works

**0–100%** — Controls hardware brightness directly via DisplayServices.

**Above 100%** — Hardware brightness stays maxed. A full-screen transparent Metal overlay in EDR color space uses `multiplyBlendMode` compositing to push every pixel's luminance into the XDR range.

The overlay runs at 3fps when idle (minimal GPU impact) and bumps to 60fps while you're adjusting the slider.

## Brightness keys

If you grant Accessibility access, sundial. intercepts your keyboard brightness keys (F1/F2) so they work seamlessly through the full range — past 100% they step up the XDR overlay instead of hitting the ceiling.

On first launch, you'll be prompted to grant access in **System Settings → Privacy & Security → Accessibility**.

## Is this safe?

Yes. This technique doesn't bypass any hardware protection. The display firmware controls thermal limits and backlight current regardless of what software requests. You're using the same HDR luminance path that activates when watching HDR content. The OS and display hardware will thermal-throttle if needed.

Practical considerations at sustained high brightness:
- Higher battery drain
- Display area may get warm (triggering the system's own thermal management)

## Credits

Inspired by [BrightXDR](https://github.com/starkdmi/BrightXDR), [BrightIntosh](https://github.com/niklasr22/BrightIntosh), and [BetterDisplay](https://github.com/waydabber/BetterDisplay).

## License

MIT
