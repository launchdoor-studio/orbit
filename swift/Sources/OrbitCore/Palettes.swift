// Ported from botttle's theme/palettes.rs by a script; the Botttle palettes
// are renamed Orbit. The Gruvbox, One, and VS Code palettes use those
// projects' published terminal colors; the Cursor and OpenCode palettes are
// approximations of those editors' look, matched by eye.

extension Palette {
    public static let all: [Palette] = [
        Palette(
            name: "Orbit Dark", appearance: .dark,
            background: 0x0e0e0f, foreground: 0xe2e0dc, accent: 0xc8875a,
            cursor: 0xd99a6c, selection: 0x3a2e25,
            ansi: [
                0x15181e, 0xf2777a, 0x7fd88f, 0xe6c07b, 0x7aa2f7, 0xbb9af7, 0x56c6d6, 0xc3c9d5,
                0x4c5262, 0xff9098, 0x9be7a9, 0xf5d08a, 0x96b7ff, 0xd0b4ff, 0x79ddec, 0xedf0f6,
            ]),
        Palette(
            name: "Orbit Light", appearance: .light,
            background: 0xfbfaf8, foreground: 0x1f1d1b, accent: 0xa8643a,
            cursor: 0xa8643a, selection: 0xf0dccb,
            ansi: [
                0x2b3040, 0xc0392b, 0x3f8f4f, 0xa07400, 0x2f5fd0, 0x8b3fbf, 0x0f7f8f, 0x6b7286,
                0x4a5163, 0xd9534f, 0x4faf63, 0xc08a00, 0x4c7ee8, 0xa055d6, 0x1f9fb0, 0x1e2230,
            ]),
        Palette(
            name: "Gruvbox Dark", appearance: .dark,
            background: 0x282828, foreground: 0xebdbb2, accent: 0xfabd2f,
            cursor: 0xfe8019, selection: 0x504945,
            ansi: [
                0x282828, 0xcc241d, 0x98971a, 0xd79921, 0x458588, 0xb16286, 0x689d6a, 0xa89984,
                0x928374, 0xfb4934, 0xb8bb26, 0xfabd2f, 0x83a598, 0xd3869b, 0x8ec07c, 0xebdbb2,
            ]),
        Palette(
            name: "Gruvbox Light", appearance: .light,
            background: 0xfbf1c7, foreground: 0x3c3836, accent: 0xb57614,
            cursor: 0xaf3a03, selection: 0xd5c4a1,
            ansi: [
                0xfbf1c7, 0xcc241d, 0x98971a, 0xd79921, 0x458588, 0xb16286, 0x689d6a, 0x7c6f64,
                0x928374, 0x9d0006, 0x79740e, 0xb57614, 0x076678, 0x8f3f71, 0x427b58, 0x3c3836,
            ]),
        Palette(
            name: "One Dark", appearance: .dark,
            background: 0x282c34, foreground: 0xabb2bf, accent: 0x61afef,
            cursor: 0x61afef, selection: 0x3e4451,
            ansi: [
                0x282c34, 0xe06c75, 0x98c379, 0xe5c07b, 0x61afef, 0xc678dd, 0x56b6c2, 0xabb2bf,
                0x5c6370, 0xe88d94, 0xb0d49a, 0xf0cf9a, 0x86c3f5, 0xd79ce6, 0x7fcbd4, 0xffffff,
            ]),
        Palette(
            name: "One Light", appearance: .light,
            background: 0xfafafa, foreground: 0x383a42, accent: 0x4078f2,
            cursor: 0x4078f2, selection: 0xd7d9dd,
            ansi: [
                0x383a42, 0xe45649, 0x50a14f, 0xc18401, 0x4078f2, 0xa626a4, 0x0184bc, 0xa0a1a7,
                0x696c77, 0xd8544a, 0x469a45, 0xad7500, 0x3a6cd8, 0x94258f, 0x0176a8, 0x090a0b,
            ]),
        Palette(
            name: "Cursor Dark", appearance: .dark,
            background: 0x141414, foreground: 0xd6d6d6, accent: 0x5b9dff,
            cursor: 0x5b9dff, selection: 0x264f78,
            ansi: [
                0x1a1a1a, 0xf14c4c, 0x23d18b, 0xe5c07b, 0x5b9dff, 0xd670d6, 0x29b8db, 0xd4d4d4,
                0x666666, 0xff6d6d, 0x4bf0a7, 0xffe066, 0x82b6ff, 0xe294e2, 0x55d0eb, 0xf2f2f2,
            ]),
        Palette(
            name: "Cursor Light", appearance: .light,
            background: 0xffffff, foreground: 0x2b2b2b, accent: 0x2f6feb,
            cursor: 0x2f6feb, selection: 0xcfe3ff,
            ansi: [
                0x2b2b2b, 0xcd3131, 0x1a8c3a, 0x9a6700, 0x2f6feb, 0xa020a0, 0x0d7d92, 0x767680,
                0x545460, 0xd93f3f, 0x2aa84a, 0xb07d00, 0x4b86f0, 0xb63bb6, 0x1897ad, 0x1a1a1a,
            ]),
        Palette(
            name: "OpenCode Dark", appearance: .dark,
            background: 0x0a0a0a, foreground: 0xe4e4e4, accent: 0xf5a97f,
            cursor: 0xf5a97f, selection: 0x2a2a2a,
            ansi: [
                0x1a1a1a, 0xef6b6b, 0x9ec97f, 0xf5a97f, 0x8fb7d9, 0xc4a1d9, 0x89c9c4, 0xc9c9c9,
                0x5c5c5c, 0xff8a8a, 0xb7e09a, 0xffc59b, 0xaacdf0, 0xdcbcf0, 0xa6e0da, 0xf4f4f4,
            ]),
        Palette(
            name: "OpenCode Light", appearance: .light,
            background: 0xfcfcfc, foreground: 0x1a1a1a, accent: 0xc26a2b,
            cursor: 0xc26a2b, selection: 0xe2e2e2,
            ansi: [
                0x1a1a1a, 0xc44545, 0x4a7f36, 0xc26a2b, 0x3b6f9e, 0x7d4f9e, 0x2f7f79, 0x6f6f6f,
                0x4a4a4a, 0xd75f5f, 0x5f9945, 0xd98543, 0x4f86bb, 0x9464bb, 0x3f9a93, 0x0f0f0f,
            ]),
        Palette(
            name: "VS Code Dark", appearance: .dark,
            background: 0x1e1e1e, foreground: 0xcccccc, accent: 0x007acc,
            cursor: 0xaeafad, selection: 0x264f78,
            ansi: [
                0x000000, 0xcd3131, 0x0dbc79, 0xe5e510, 0x2472c8, 0xbc3fbc, 0x11a8cd, 0xe5e5e5,
                0x666666, 0xf14c4c, 0x23d18b, 0xf5f543, 0x3b8eea, 0xd670d6, 0x29b8db, 0xe5e5e5,
            ]),
        Palette(
            name: "VS Code Light", appearance: .light,
            background: 0xffffff, foreground: 0x333333, accent: 0x0066b8,
            cursor: 0x005fb8, selection: 0xadd6ff,
            ansi: [
                0x000000, 0xcd3131, 0x00bc00, 0x949800, 0x0451a5, 0xbc05bc, 0x0598bc, 0x555555,
                0x666666, 0xcd3131, 0x14ce14, 0xb5ba00, 0x0451a5, 0xbc05bc, 0x0598bc, 0xa5a5a5,
            ]),
    ]

    public static func named(_ name: String) -> Palette? {
        all.first { $0.name == name }
    }
}
