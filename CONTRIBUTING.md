# Contributing to Glanceify

Thanks for helping! Glanceify is a single-process SwiftUI/AppKit app with no third-party dependencies.

```bash
swift build            # debug build
swift test             # unit tests
scripts/build-app.sh   # release .app in build/
GLANCEIFY_DEMO=1 build/Glanceify.app/Contents/MacOS/Glanceify   # run with invented data
```

- Use **demo mode** for screenshots; never commit images that show real mail, messages, contacts or paths.
- Keep it dependency-free and keep ambient CPU low (see the Performance section of the README).
- New widget data sources must be local-first and must never send content off the Mac without an explicit opt-in.
- Open an issue before large changes. Spanish and English are both welcome in issues and PRs.
