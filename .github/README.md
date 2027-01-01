# Tempo: video speed control for Safari on Mac

**English** · [中文说明](../README.md) · [Full documentation](../README_EN.md)

A Safari extension that sets the playback speed of any video or audio on the web, from the keyboard, and remembers it per site.

<p align="center"><img src="../docs/media/demo-en.gif" width="800" alt="Tempo: change video playback speed from the Safari toolbar panel"></p>

## Install

Download the DMG from the [latest release](https://github.com/zengtianli/tempo-oss/releases/latest), or with the [GitHub CLI](https://cli.github.com):

```bash
gh release download -R zengtianli/tempo-oss -p '*.dmg'
```

Open the DMG and drag Tempo to Applications. macOS 14 or later, Apple Silicon or Intel. Signed with a Developer ID and notarized by Apple. Then turn it on in Safari, Settings, Extensions, and choose the websites it may access. The interface is available in English and Chinese.

## What it does

- `D` and `A` go faster and slower, `S` switches between normal and your last speed, `X` and `Z` skip forward and back. All of them can be changed.
- One speed for every tab, or a different one for each site. You can also turn it off for a site.
- Shortcuts work only when the page has media and you are not typing.
- A command line sets the speed and the rules for each site.

[Website](https://app-mac-tempo.tianli.cyou/) (Chinese) · [Releases](https://github.com/zengtianli/tempo-oss/releases) · [Report an issue](https://github.com/zengtianli/tempo-oss/issues)

Made by [Tianli Zeng](https://tianli.cyou/en)

MIT license. The features were inspired by [Global Speed](https://github.com/polywock/globalSpeed); the code is its own.
