# InterMIND Microphone

A virtual microphone for macOS. The [InterMIND](https://intermind.com) app plays your translated voice into it, and Zoom, Microsoft Teams, Google Meet or any other call app records from it as from an ordinary microphone named **InterMIND**.

**This is a modified version of [BlackHole](https://github.com/ExistentialAudio/BlackHole)**, © 2019 Existential Audio Inc., used and distributed under the [GNU General Public License v3.0](LICENSE). Modified by MindMeeting OÜ, first on 31 December 2026. It is not an official BlackHole build and it is not supported by Existential Audio. If you need a general-purpose loopback driver, use BlackHole itself.

## What is changed

BlackHole's source files are not edited. `git diff v0.7.3 -- BlackHole BlackHole.xcodeproj` is empty, and CI checks that on every push. Everything that differs is set at build time by [InterMIND/build.sh](InterMIND/build.sh), through the build options BlackHole provides for this:

| | BlackHole 2ch | This build |
|---|---|---|
| Device name | BlackHole 2ch | InterMIND |
| Manufacturer | Existential Audio Inc. | InterMIND |
| Device UID | `BlackHole2ch_UID` | `InterMIND_UID` |
| Driver bundle | `BlackHole2ch.driver` | `InterMIND.driver` |
| Bundle identifier | `audio.existential.BlackHole2ch` | `com.intermind.microphone` |
| Plug-in factory UUID | `e395c745-4eea-4d94-bb92-46224221047c` | `f1458749-4788-4903-a252-4bcca7f350b2` |
| Icon | BlackHole | InterMIND |
| Volume slider | changes the level | has no effect: audio always passes at unity gain (`kEnableVolumeControl=false`) |
| After install | the installer asks to restart the Mac | no restart: the installer restarts the audio service |

The different identifiers let this driver be installed next to BlackHole without either touching the other. The fixed gain is there because a virtual microphone left at 60% makes a voice 26 dB quieter, and nobody thinks to look at that slider.

Everything we added is in [InterMIND/](InterMIND/), plus this README, `.gitignore` and the CI workflow.

## Install

Download `InterMIND-Microphone-<version>.pkg` from [Releases](https://github.com/jilarganti/intermind-microphone/releases) and open it, or install it from Terminal:

```sh
sudo installer -pkg InterMIND-Microphone-<version>.pkg -target /
```

It asks for an administrator password. No restart is needed; sound in running apps may drop for a second or two while macOS loads the driver. The same command installs it silently on a managed fleet.

The driver in a release is signed with our Developer ID and notarized by Apple. From 0.7.3.2 the installer and the uninstaller packages are signed and notarized too, so a double click opens them. The packages of 0.7.3.1 are not signed: macOS stops a double click on them, and the command above installs them as they are.

Then choose **InterMIND** as the microphone in your call app. Requires macOS 12 or later, Apple silicon or Intel.

The microphone and speakers macOS uses by default stay as they were. The one exception is a Mac that has no microphone at all: macOS then lists InterMIND as its input, as it would with any only device.

## Remove

`sudo installer -pkg InterMIND-Microphone-Uninstaller-<version>.pkg -target /` with the uninstaller from [Releases](https://github.com/jilarganti/intermind-microphone/releases), or by hand:

```sh
sudo rm -rf /Library/Audio/Plug-Ins/HAL/InterMIND.driver
sudo pkgutil --forget com.intermind.microphone
sudo killall -9 coreaudiod
```

## Build from source

Needs a Mac with Xcode.

```sh
git clone https://github.com/jilarganti/intermind-microphone.git
cd intermind-microphone
./InterMIND/build.sh
```

The result is in `dist/`: the installer, the uninstaller and their SHA-256 sums. Without signing identities the driver gets an ad-hoc signature and the packages are unsigned, which is enough to install them on your own Mac from the command line. The script's header lists the environment variables for a Developer ID signature and notarization.

To check a build on a clean Mac, run `./InterMIND/test/install-test.sh`. It installs the driver from a package marked as downloaded from the internet, checks that the microphone appears without a restart under the right names, that audio passes through at unity gain with the slider at 60%, that the system's default microphone and speakers stay the same, and that the uninstaller removes it. CI runs the same on macOS 15 and 26, Apple silicon and Intel, and once more next to stock BlackHole.

## Versions

`InterMIND/VERSION` is the BlackHole tag the build is based on plus our own revision: `0.7.3.1` is BlackHole v0.7.3, first build; `0.7.3.2` is the same driver in signed packages. The `master` branch follows upstream; `intermind` is `master` plus our files. Each release is built from a tag on `intermind`, so the source of any installer is this repository at the tag with the installer's version.

## Licence

GPL-3.0, the same as BlackHole: see [LICENSE](LICENSE). That covers BlackHole's code and everything in [InterMIND/](InterMIND/) (© 2026 MindMeeting OÜ). The installer shows the licence and links here.

The InterMIND app is a separate program and is not part of this repository. It uses this microphone through the macOS audio system, the same way any other app does.

"BlackHole" and the BlackHole logo are trademarks of Existential Audio Inc. and are used here only to identify the upstream project. The InterMIND name and logo belong to MindMeeting OÜ; the licence above covers the code and does not give a right to use them. If you distribute your own build, give it your own name, icon and identifiers.
