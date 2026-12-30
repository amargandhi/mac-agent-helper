# Languages

Every text a person reads is one entry in `Sources/AppUI/Languages/<language>.xcstrings`, and `say("Panel.helperDown")` shows it. `en-GB` is the list the others are measured against. macOS chooses the language, for the Mac or for this app alone in System Settings.

## A new or changed text
1. In Swift: `say("Page.name", value, …)`. Whole sentences only, never one made of pieces. Pass a count as a number and first, so the language can choose its plural. Names, dates, sizes, percentages and lists come from `Figures`.
2. Neon writes the words, in each language as a text of its own. Nobody else does. Put them in with `tools/language.py take <language> <file>`, where the file is JSON: key to text, or key to `{"one": …, "other": …}`.
3. `LanguageTests` fails when a key has no text, when a language has one text less than the English, and when a text is typed straight into a view.

## A new language
One file and nothing else: `<language>.xcstrings` in that folder. `tools/language.py missing <language>` gives everything it needs with the plural forms; `take` puts the answers in and refuses a text with other values; `check` says what is left. `tools/bundle.sh` puts in the app only languages that have every text, and tells macOS about exactly those. A text that is missing while you build comes from the nearest language (zh-Hant-HK, zh-Hant, zh), then from English.

## Rules for layout
No text in pictures. `leading` and `trailing`, never left and right. Arrows that mean on or back are `chevron.forward` and `chevron.backward`, which turn round by themselves. A key that a language's typing help uses (Return, Escape, arrows) belongs to it until the word is finished.

The sentences the helper sends: `docs/CONTRACT.md`, "Sentences in other languages".

## Look at a language before it is offered

`tools/language.py draw APP FOLDER zh-Hans my/pl.xcstrings` draws every page of a built app from made-up data, light and dark. `DRAW="--window"`, `"--panel"` or `"--settings"` draws one part.
`tools/language.py pretend de de.xcstrings` makes a stand-in with words 60% longer, and `pretend ar ar.xcstrings` one in Arabic letters.

Not ready yet: a language that reads from right to left. In the pictures its words are right, but the page is not mirrored. Mend that before one is offered.
