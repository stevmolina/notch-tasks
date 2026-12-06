# Notch sections as plugins

A notch section is one page in the open island. Tasks and the scratchpad are
sections now. The other 16 modules stay on the `NotchModule` enum with their
existing code paths.

## The pieces

- `NotchSection` (`Sources/Vorssaint/Services/Notch/NotchSection.swift`):
  the protocol. A section says its module, its title, when it is enabled,
  which closed-island activity it claims and where that activity sits, which
  views draw its page, strips and settings row, and what happens on open.
- `NotchSectionRegistry`: the shared lookup. Call sites ask it for the two
  migrated modules and keep their old code as the fallback, so an unwired
  section renders exactly what it did before.
- `TasksSection`, `ScratchpadSection`: the two built-in descriptors, next to
  the protocol. They hold no view code, so the unit tests can use them.
- `NotchBuiltinSections` (`Sources/Vorssaint/UI/Notch/`): installs the real
  views at launch. This file is app-only; the tests never see it.

## Adding a section

Say you want a Hello page behind a new `greet` module:

```swift
struct HelloSection: NotchSection {
    let module: NotchModule = .greet // a new enum case, with symbol and shortcut
    var pageView: (CGSize) -> AnyView = { size in AnyView(HelloView(size: size)) }

    func title(_ language: AppLanguage) -> String {
        FeatureStrings.hello(language).title
    }

    func isEnabled(defaults: UserDefaults) -> Bool {
        AppFeature.hello.isAvailable(in: defaults)
    }

    func onOpen() { HelloService.shared.refresh() }
}
```

Then register it in `NotchBuiltinSections.register()`:

```swift
NotchSectionRegistry.shared.register(HelloSection())
```

The example is a sketch, not compiled: `.greet`, `HelloView` and
`FeatureStrings.hello` would be yours to add.

The registry carries the page, the title, the enable check and the open
hook. It does not yet replace every switch on `NotchModule`. A new module
still needs:

- the enum case, with its symbol and shortcut key beside the others;
- a case in the remaining exhaustive switches, which the compiler will list
  for you (`NotchView`, `NotchMirrorView`, `NotchSupport`, `NotchSettings`);
- for a live closed-island strip, a `NotchCompactActivity` case and its
  strip view, since strips are still drawn by those switches.

Moving those switches behind the registry is the next step.

## Closed-island order

Most sections claim no activity. A section that draws a live strip declares
its `compactActivity` and a `compactPriority`. Higher runs later. The
established order is timer 0, watch 1, downloads 2, agents 3, calendar 4,
music 5, tasks 6, keepAwake 7. Keep a new activity at the end unless it must
preempt one of these, and say why in the pull request. Ties keep their
incoming order.

## Strings and settings

A new section needs its title in all 15 languages before it ships, in the
same strings file pattern the built-ins use. No English-only fallbacks.
User preferences must join the settings backup like every other preference;
machine-specific state and private content stay excluded. New defaults keys
belong in the backup coverage tests.

## Tests

The `plugins` suite (`Tests/NotchPluginTests.swift`, run with
`./build.sh --test-suite=plugins`) covers lookup, enable checks, the
closed-island order, a fake section, and the open hook. Extend it when you
add a section: resolve the new module through an isolated registry, show the
order is unchanged, and show the fake still disturbs nothing.
