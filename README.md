# Stitch

A Mac app that works out the order of video clips cut from the same footage, lets you rearrange them, and renders the result as one file.

Everything runs locally with macOS's own video frameworks. There is no network code, and source files are only ever read.

## Use

    ./scripts/build-app.sh
    open build/Stitch.app

Drop a folder of clips on the window. Needs macOS 15 and Xcode.

- Each tile shows a clip's first and last frame, so the two pictures either side of a cut sit next to each other.
- A green link marks a cut where the picture continues. An orange hand marks one you placed yourself. Click either to watch the cut.
- Drag a clip within its group, into another group, or into a gap to stand alone. Drag a group by its header.
- Clips with no match stay on their own, in filename order. Select one to see others that look like the same scene.

The arrangement for each folder is saved in `~/Library/Application Support/Stitch` (file paths and order only).

## How matching works

Each clip's last frame is compared with every other clip's first frame. Two clips are linked when the difference is about the size of
normal frame-to-frame motion and clearly smaller than for any other candidate. Black frames never count as evidence.
Repeated footage at a cut (up to 2 seconds) is detected and skipped. See `Sources/StitchCore/Matcher.swift`.

## Develop

    swift test
    swift run stitch-cli demo /tmp/demo      # synthetic clips with a known order
    swift run stitch-cli match <folder>      # print the groups
    swift run stitch-cli render <folder> out.mp4 [hevc]

`videos/` and all video files are ignored by git.

## Licence

[Apache 2.0](LICENSE). Use, change, share or sell it as you like, in open or closed projects.

- **Credit:** if you distribute Stitch or something built from its code, the licence requires you to include the [NOTICE](NOTICE) text and keep the copyright notices. The notice links back to https://github.com/Antnee/stitch.
- **Changes:** please send improvements back as a pull request. This is a request, not a condition. See [CONTRIBUTING.md](CONTRIBUTING.md).
