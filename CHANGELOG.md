# Changelog

## [0.5.0](https://github.com/getathina/owlside/compare/v0.4.0...v0.5.0) (2026-12-05)


### Features

* name the app Owlside in its bundle and release files ([0d944be](https://github.com/getathina/owlside/commit/0d944be68743a98c0407dd3a242accc40f827c35))

## [0.4.0](https://github.com/getathina/owlside/compare/v0.3.0...v0.4.0) (2026-12-04)


### Features

* call the app and its mentor Owlside in everything people see ([#209](https://github.com/getathina/owlside/issues/209)) ([372c9c5](https://github.com/getathina/owlside/commit/372c9c5a59c28e87b4d57de1f692c2b2ebbc7d70))

## [0.3.0](https://github.com/getathina/athina/compare/v0.2.3...v0.3.0) (2026-12-02)


### Features

* pick an app to exclude in the file chooser, and label the identifier field ([#173](https://github.com/getathina/athina/issues/173)) ([63dd04e](https://github.com/getathina/athina/commit/63dd04ef054aaaf87c9dec4f3254af7f7e28d184))
* triage with TypeSafe's Jev and default the mentor to Opus 5.5 and GPT-6 Astra ([#194](https://github.com/getathina/athina/issues/194)) ([646fddc](https://github.com/getathina/athina/commit/646fddcaaa4f367899ff56397ce08500cd6e64ce))


### Bug fixes

* **debug-panel:** keep its text fields at their own height between renders ([#199](https://github.com/getathina/athina/issues/199)) ([7cc8eab](https://github.com/getathina/athina/commit/7cc8eab016c3c4442d6da8579deb311f78d2fb0b))
* **e2e:** make the control API's choose wait for the pop-up's own menu ([#201](https://github.com/getathina/athina/issues/201)) ([fda1cae](https://github.com/getathina/athina/commit/fda1cae72c71b4e15ff45261d045311ac2e19506))
* interface wording, formats and layout polish ([#172](https://github.com/getathina/athina/issues/172)) ([5f1ed14](https://github.com/getathina/athina/commit/5f1ed1420b7cda0ef46a87ca248af8a1d85f6839))
* journal why a follow-up has no answer as a kind, with the provider asked ([#184](https://github.com/getathina/athina/issues/184)) ([c1b041a](https://github.com/getathina/athina/commit/c1b041aa9e35997554f4d67d0de178e9cb6fe3ff))
* **journal:** read rows by column name and leave out values only a newer build knows ([#186](https://github.com/getathina/athina/issues/186)) ([0535010](https://github.com/getathina/athina/commit/05350105b62fc06c20932c92e3b91975aa370ab2))
* keep settings ranges, launch flag reading, default models and key access each in one place ([#185](https://github.com/getathina/athina/issues/185)) ([95307c3](https://github.com/getathina/athina/commit/95307c3860719ca9281b74b7e41160620722932c))
* keep the toast, Setup and Settings whole on a short screen ([#174](https://github.com/getathina/athina/issues/174)) ([d4d75c3](https://github.com/getathina/athina/commit/d4d75c34d81d1840d9e1b911959b655f739bd24e))
* **mentor-loop:** hold calls while off or on an unread spend, and report reply and read failures ([#177](https://github.com/getathina/athina/issues/177)) ([d68fdc8](https://github.com/getathina/athina/commit/d68fdc8ca31ddba119974adb57c69bf35b3860a2))
* save consent answers at once, and say when a settings save or Delete Everything does not succeed ([#183](https://github.com/getathina/athina/issues/183)) ([7ffc6f5](https://github.com/getathina/athina/commit/7ffc6f572d6c903b5514b94037af14c12cd6deaa))
* say first look, not Triage, in the menu and debug panel ([#181](https://github.com/getathina/athina/issues/181)) ([85a2c6c](https://github.com/getathina/athina/commit/85a2c6ce111cdbbbc5ddd407752a719f40d17cc4))
* say what to do next in error sentences, shortcut refusals and talk-back notes ([#176](https://github.com/getathina/athina/issues/176)) ([88a904d](https://github.com/getathina/athina/commit/88a904dbc7e3d39f2f8bf4e0e6f9b7ea42106204))
* **sensing:** wait for focus to settle after a pause, idle or excluded app ([#190](https://github.com/getathina/athina/issues/190)) ([a968180](https://github.com/getathina/athina/commit/a968180f39f97c8c7ec18be1ee3ac99bdfd63242))
* **settings:** exclude every Mac app of each default password manager ([#198](https://github.com/getathina/athina/issues/198)) ([56fac5b](https://github.com/getathina/athina/commit/56fac5bab3ddbf5daea5680822d9d325afbf93d2))
* **settings:** put the Models, Understanding and Capture settings in plain words ([#171](https://github.com/getathina/athina/issues/171)) ([563f530](https://github.com/getathina/athina/commit/563f5303e7b618e0e463e6661c66f9d3064b49ec))
* **settings:** Restore Defaults keeps added apps, Never for This rules get Undo, and Undo waits for VoiceOver ([#175](https://github.com/getathina/athina/issues/175)) ([289d04c](https://github.com/getathina/athina/commit/289d04c4a43a41a5b6774b2a8c942e8f99e07d38))
* show the footers a person must read to decide in the primary colour ([#170](https://github.com/getathina/athina/issues/170)) ([1a623d2](https://github.com/getathina/athina/commit/1a623d2042585936c9aba48a6c1d53024d47ff80))
* **toast:** keep the secondary lines and the main button readable at 4.5:1 ([#200](https://github.com/getathina/athina/issues/200)) ([c765363](https://github.com/getathina/athina/commit/c76536303313eeb879806a4c28c3582317cd0692))
* wait in the control API without Clock.sleep(for:) ([#193](https://github.com/getathina/athina/issues/193)) ([3d092df](https://github.com/getathina/athina/commit/3d092df0d512d6734595bc20d4aeed58d729c016))


### Performance

* **replay:** keep only the newest calls the replay client served ([#160](https://github.com/getathina/athina/issues/160)) ([e52e203](https://github.com/getathina/athina/commit/e52e203bac7d36dc3947d1a165a63bf187e864d7))

## [0.2.3](https://github.com/getathina/athina/compare/v0.2.2...v0.2.3) (2026-11-29)


### Bug fixes

* **sensing:** leave excluded apps' windows out of every screenshot ([#154](https://github.com/getathina/athina/issues/154)) ([3541f68](https://github.com/getathina/athina/commit/3541f6820c45513553bbeefb7e47074f15c67422))
* stop all sensing at pause and idle, and show nothing from before a withdrawal or deletion ([#168](https://github.com/getathina/athina/issues/168)) ([fc0db21](https://github.com/getathina/athina/commit/fc0db215e3f8980ec6baf60dcbeaff461af4715d))


### Performance

* **journal:** read the debug timeline from a covering index ([#163](https://github.com/getathina/athina/issues/163)) ([5caf67b](https://github.com/getathina/athina/commit/5caf67b1dc59de379e62c36ce1f7fe816bc83b39))
* **journal:** read the rolling window from the stored text, not the block JSON ([#162](https://github.com/getathina/athina/issues/162)) ([1a56f08](https://github.com/getathina/athina/commit/1a56f08a6d31f572112f8cba2e8db4ad0211738d))
* **sensing:** read only the window for the callout's anchor check ([#161](https://github.com/getathina/athina/issues/161)) ([b26801e](https://github.com/getathina/athina/commit/b26801e3934071b4a069dbc22b93a5d978945ee2))

## [0.2.2](https://github.com/getathina/athina/compare/v0.2.1...v0.2.2) (2026-11-29)


### Bug fixes

* **talk-back:** tie each recording to the press that started it ([#158](https://github.com/getathina/athina/issues/158)) ([16f00a5](https://github.com/getathina/athina/commit/16f00a5875bf868494cb7e28b211f6693366878a))

## [0.2.1](https://github.com/getathina/athina/compare/v0.2.0...v0.2.1) (2026-11-22)


### Bug fixes

* keep a just-shown note out of screen captures and add a make demo recording ([#135](https://github.com/getathina/athina/issues/135)) ([05cc7a7](https://github.com/getathina/athina/commit/05cc7a7f7278454364283df724476dced2313e7a))
* lay the Setup window on one grid and say what each setting enables, not how Athina does it ([#143](https://github.com/getathina/athina/issues/143)) ([4d2cbb3](https://github.com/getathina/athina/commit/4d2cbb3e2c4188ceb256f314fb6e8c27098c5066))
* release the data directory lock before closing it ([#148](https://github.com/getathina/athina/issues/148)) ([ee03a14](https://github.com/getathina/athina/commit/ee03a14fb5c72253785e40188cf7e50175f36142))
* **sensing:** stop in-flight work at pause, withdrawal and clear ([#153](https://github.com/getathina/athina/issues/153)) ([f59da18](https://github.com/getathina/athina/commit/f59da181b10dc9bcfad469f11fb0eed0922bb0f0))

## [0.2.0](https://github.com/getathina/athina/compare/v0.1.0...v0.2.0) (2026-09-29)


### ⚠ BREAKING CHANGES

* remove the one-time move of Mentor's data ([#110](https://github.com/getathina/athina/issues/110))
* macOS keys Screen Recording and Accessibility to the bundle identifier, so both must be granted again by hand for Athina in System Settings, and the app must then be quit and reopened. The first launch also shows the system's keychain prompt for the item saved under com.ahcarpenter.mentor; Always Allow copies the key across, Deny means pasting it into Settings > Models instead. See README, "Coming from Mentor".

### Features

* add Mentor foundation with sensing, journal, and debug panel ([#1](https://github.com/getathina/athina/issues/1)) ([c9d2cf5](https://github.com/getathina/athina/commit/c9d2cf5179db1eecda46b3328bde46f830ac1bbf))
* add OpenAI and OpenCode as model providers ([#117](https://github.com/getathina/athina/issues/117)) ([3ec3ed9](https://github.com/getathina/athina/commit/3ec3ed941b820bd7084c1b4a204c92b6cbe16c68))
* **callout:** mark the spot with a pointer colour and fold notes into three kinds ([#125](https://github.com/getathina/athina/issues/125)) ([a42929d](https://github.com/getathina/athina/commit/a42929d3f9f0b16c149a98a5b61229026f038b76))
* carry a standing understanding of the user's goal across mentor calls ([#8](https://github.com/getathina/athina/issues/8)) ([d841149](https://github.com/getathina/athina/commit/d84114909881cbeea28b0106f683f618abd1747c))
* conform every Mentor surface to the macOS Human Interface Guidelines ([#9](https://github.com/getathina/athina/issues/9)) ([ccf0db1](https://github.com/getathina/athina/commit/ccf0db1a6393f5e905478fb22c85e244d0c223ec))
* **consent:** ask for consent before sensing or sending anything ([#98](https://github.com/getathina/athina/issues/98)) ([e2a97ca](https://github.com/getathina/athina/commit/e2a97ca4d5912745f5f3e356249fbe5c59313273))
* **debug-panel:** open the debug panel from Settings once enabled ([#25](https://github.com/getathina/athina/issues/25)) ([a0e829b](https://github.com/getathina/athina/commit/a0e829ba2f7b5f909cd3c7dac5d01864611c73d5))
* declare mentorship contexts and hold the mentor loop inside them ([#4](https://github.com/getathina/athina/issues/4)) ([f15680b](https://github.com/getathina/athina/commit/f15680b342e58c5bc0efa86de3388c85c4bbfd40))
* **icons:** add the app icon and an owl menu bar mark built from vector masters ([#14](https://github.com/getathina/athina/issues/14)) ([4c77c7f](https://github.com/getathina/athina/commit/4c77c7fd1132cbd21fc603634d729cc5043408c0))
* **mark:** replace the owl with the Gaze and add a glaukos accent colour ([#122](https://github.com/getathina/athina/issues/122)) ([8b62793](https://github.com/getathina/athina/commit/8b62793abd0f01391e1ed898cec477c302e5eac5))
* **menu:** name the model that answered the latest call in the menu ([#97](https://github.com/getathina/athina/issues/97)) ([04aa4bf](https://github.com/getathina/athina/commit/04aa4bfdfbc44c5338f2700d665b310cb342af9e))
* **menu:** show Debug Panel in the menu while its Settings switch is on ([#31](https://github.com/getathina/athina/issues/31)) ([de1761a](https://github.com/getathina/athina/commit/de1761aa9f7da07ab760e70cab727fcb755676b5))
* overlay callouts and push-to-talk follow-ups ([#7](https://github.com/getathina/athina/issues/7)) ([3aac6a3](https://github.com/getathina/athina/commit/3aac6a3122fbe58407042cb63012bbf0740d2fc0))
* rename the app from Mentor to Athina and migrate its data ([#18](https://github.com/getathina/athina/issues/18)) ([c24c08a](https://github.com/getathina/athina/commit/c24c08ad61b6c1274ea9e601fd26e99b9bcf5f85))
* replace the Consent and Permissions windows with one Setup window ([#127](https://github.com/getathina/athina/issues/127)) ([a1a6b8f](https://github.com/getathina/athina/commit/a1a6b8f0c1ea38369a5deaf0c27cbf60e7912083))
* **sandbox:** detect the App Sandbox at runtime and keep a sandboxed run's ids and paths its own ([#27](https://github.com/getathina/athina/issues/27)) ([d2f5ebf](https://github.com/getathina/athina/commit/d2f5ebf3a8e2ec992359759dee449a3c944dfc23))
* **settings:** fold Settings into five panes and list History by day ([#132](https://github.com/getathina/athina/issues/132)) ([b5e0fcb](https://github.com/getathina/athina/commit/b5e0fcb7098b86f8381f6a5d173116a52c20e964))
* **shortcuts:** run the global keyboard shortcuts and their recorder on KeyboardShortcuts ([#85](https://github.com/getathina/athina/issues/85)) ([ee0c682](https://github.com/getathina/athina/commit/ee0c682ee7254fcf13d5a1ef0ee69a57b3ca355c))
* two-tier Claude mentor loop with suggestion toasts and hourly spend cap ([#2](https://github.com/getathina/athina/issues/2)) ([ab58e31](https://github.com/getathina/athina/commit/ab58e31045b6175c2a40bc838addb1f8204d3d48))


### Bug fixes

* address the UI/UX review's accessibility, safety and clarity findings ([#121](https://github.com/getathina/athina/issues/121)) ([fb97d89](https://github.com/getathina/athina/commit/fb97d89aeaf4b66b49285201be130b9d29a70c61))
* **capture:** keep capture triggers noted while a capture is in flight ([#11](https://github.com/getathina/athina/issues/11)) ([aef9539](https://github.com/getathina/athina/commit/aef953922b4e6de2482ab49489984b203df245da))
* **debug-panel:** say why the debug panel shows no frame after Clear Journal ([#100](https://github.com/getathina/athina/issues/100)) ([17098e4](https://github.com/getathina/athina/commit/17098e4c18470e99a89569c67f19ca1d27091d2a))
* **debug-panel:** show each Timeline row once in the debug panel ([#28](https://github.com/getathina/athina/issues/28)) ([aede746](https://github.com/getathina/athina/commit/aede746302a900c9def4b778b30e49703dcbb445))
* hold the understanding surfaces to the macOS HIG ([#15](https://github.com/getathina/athina/issues/15)) ([195a7bc](https://github.com/getathina/athina/commit/195a7bc78f4b63b82d0a6b74ecc983fb380a668e))
* **icons:** exchange the idle and paused owl marks ([#17](https://github.com/getathina/athina/issues/17)) ([64f11f1](https://github.com/getathina/athina/commit/64f11f1def98c8faf787cf14bc42b3868bffb471))
* **journal:** keep History, the call log and the debug Timeline live via GRDB ([#102](https://github.com/getathina/athina/issues/102)) ([d71840b](https://github.com/getathina/athina/commit/d71840b5b7a47d8f926f641316b7d89ddf0918c7))
* make the audit's four small fixes - Opus 5.5 prices, --open after a bare flag, no stray -wal, dollars doc ([#83](https://github.com/getathina/athina/issues/83)) ([d58616c](https://github.com/getathina/athina/commit/d58616c26e5fc567be761ff6519d812f073e7530))
* **menu-bar:** keep the menu bar item one width in every sensing mode ([#13](https://github.com/getathina/athina/issues/13)) ([2eddc63](https://github.com/getathina/athina/commit/2eddc639759632bbcc4cf9502041710fed077f68))
* pluralize counts in the debug panel and mentor settings ([#5](https://github.com/getathina/athina/issues/5)) ([39ff274](https://github.com/getathina/athina/commit/39ff274cc036a7ffa2449bdbe87134b84bb8c528))
* **settings:** describe the owl menu bar mark in the Privacy pane's pause shortcut footer ([#66](https://github.com/getathina/athina/issues/66)) ([e5fcaec](https://github.com/getathina/athina/commit/e5fcaec1a44bee17765efe60f35fa053397e7d1c))
* **toast:** dismiss the suggestion toast on a click outside it ([#3](https://github.com/getathina/athina/issues/3)) ([4107217](https://github.com/getathina/athina/commit/41072178748300482db465ff0f3e5bcd59578f9c))


### Reverts

* restore the make check line in AGENTS.md ([#88](https://github.com/getathina/athina/issues/88)) ([92cd9e9](https://github.com/getathina/athina/commit/92cd9e921d50624b1a347e9e368199013ecca822))


### Refactoring

* remove the one-time move of Mentor's data ([#110](https://github.com/getathina/athina/issues/110)) ([2ec2d3e](https://github.com/getathina/athina/commit/2ec2d3e4fe1653d6204ea1fd9d0330ed4961be8f))
