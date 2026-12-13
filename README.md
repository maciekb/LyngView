# LyngView

**English** · [Polski](README.pl.md)

LyngView turns an Apple TV into a Now Playing display and remote for the **Lyngdorf TDAI-2210**. The amplifier plays the audio. Apple TV shows artwork, track details and amplifier status, and sends playback commands over your local network.

LyngView is an independent project. It is not affiliated with, endorsed by or supported by Lyngdorf Audio or Steinway Lyngdorf. Trademarks belong to their respective owners.

## Install on Apple TV

You need an Apple TV running tvOS 17 or later, a TDAI-2210 on the same trusted local network, and a Mac with Xcode and the tvOS SDK. The tested amplifier profile is firmware **1.1.8**. Other versions are marked unverified.

1. Open `LyngView.xcodeproj` and select the **LyngView** scheme.
2. Pair your Apple TV with Xcode and select it as the destination. [Configure signing locally](docs/development.md#apple-tv-installation) with your own Apple Developer team.
3. Choose **Run** in Xcode. For a simulator build without a signing team, see the [development guide](docs/development.md#simulator-build).

LyngView uses Polish if it is the first preferred language on Apple TV and English otherwise. Number formatting follows the system region. Track, station and input names come from the amplifier.

## First connection

1. Launch LyngView. It tries `tdai2210.local` by default.
2. If the amplifier uses a different address, open **Settings → Connection → Edit address** or select **Connection** while offline.
3. Enter the hostname or IPv4 address without a scheme or port, then select **Connect**. LyngView remembers the address.
4. Start music from a source such as Spotify Connect, or select a saved station in **Presets**.

Use the amplifier or its own remote to change the input, volume, mute, power or sound profile. LyngView displays these settings when available but does not adjust them.

## Siri Remote

| Action | How to use it |
| --- | --- |
| Navigate | Move focus with the directional controls. Press the center to select. **Back/Menu** returns one level. |
| Control playback | Use **Play/Pause** on the playback screen, even when controls are hidden. It does not control playback inside panels. Previous, Next and playback modes depend on the source. |
| Seek | Focus the progress bar, press left or right in 10-second steps, then select to confirm. Move away to cancel. |
| Read full metadata | Open **Information** and scroll down for the complete track, source and signal details. |
| Change playback mode | Open **Settings → Playback mode** for the shuffle and repeat options reported by the source. |

While music is playing, seeking is relative to the moment you confirm. While paused, the target stays fixed. A track change, pause, resume or stale position cancels the preview. With Spotify Connect, LyngView advances the bar locally and checks the position every five seconds during steady playback. A seek from a phone can take a few seconds to appear.

## While listening

Controls and time counters disappear after eight seconds of playback without remote input. The first directional press or center click reveals them without sending a command. Controls stay visible during a pause, an error or an open panel. On a recognized external input, controls can also hide once amplifier status is complete.

In **Settings → Playback appearance**, choose artwork beside the title, full-screen artwork or a typography-first layout. Under **While listening**, choose how much information stays visible:

- **Minimal** shows the title and artist.
- **Standard** adds the album and a thin progress bar.
- **Hi-Fi** (default) adds the source format and amplifier profile when available.

Input, volume and mute remain visible in all three modes when reported. Volume and mute changes also appear briefly over open panels. Missing artwork leaves room for text. Full credits remain in **Information** even when the playback screen shortens them.

**Evening mode** reduces brightness. **OLED protection** dims the screen after three and ten minutes of inactivity, including while paused. Increase Contrast prevents dimming. After ten minutes the content shifts slightly unless Reduce Motion is on.

During track or radio playback, LyngView keeps the main display awake. Normal tvOS screen saver settings apply again when playback pauses or stops, the connection drops, a panel opens or you leave the app. Selecting an external input alone does not keep the display awake.

## Presets and live radio

**Presets** lists only saved entries from the amplifier’s 20 slots (0–19). The outline shows remote focus; the speaker marks the playing source. Select a card to start playback. LyngView refreshes the list every four seconds while it is open. Select **Refresh** to reload it immediately. LyngView cannot save or delete presets.

For saved airable stations, **Previous station** and **Next station** cycle through radio presets in slot order, skipping other content. With one station, these controls are hidden. **Stop** ends the stream. **Resume** restarts it live, not at the point where you stopped. After quitting the app or changing host, input or source, choose the preset again.

## Troubleshooting

| Symptom | What to check |
| --- | --- |
| Not connected | Confirm both devices are on the same network. Try the amplifier’s IPv4 address and select **Reconnect**. Automatic retries can be up to 30 seconds apart. |
| Partially connected | Open **Settings → Connection** to see which information is missing. **Diagnostics** shows the separate player and amplifier connections. |
| Missing title, artwork or format | Check what the source reports. HDMI and analog inputs may have no track metadata. Radio may supply station artwork instead of an album cover. |
| Progress stops or seeking is unavailable | Check **Diagnostics** for position freshness and seek support. Live radio has no fixed duration. |
| Command accepted but not confirmed | Check the actual playback state before trying again. An accepted request does not prove that playback changed. |

**Information** distinguishes the reported source format from the amplifier input format. Neither measures the signal after processing. After a disconnect, retained metadata is marked as last known.

## Project resources

- [Build and installation](docs/development.md) · [Testing and limitations](docs/testing.md#verification-status)
- [Contributing](CONTRIBUTING.md) · [Reporting a security concern](SECURITY.md)
- [MIT License](LICENSE)
