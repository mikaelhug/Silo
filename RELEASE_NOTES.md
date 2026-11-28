# Silo 0.6.0

- **Steam starts reliably on the first try.** Silo never noticed the moment Steam was ready, so a cold start always waited out a 20-second timeout, and a slow sign-in or a Steam self-update could be reported as "it didn't finish starting up". Silo now sees Steam come up right away and keeps waiting while Steam is still visibly working. A force-quit or crashed Steam no longer fools the next launch into starting a game too early, and Play waits a moment for Steam to finish signing in rather than starting a game that would immediately quit.
- **DirectX 10 games work again on every graphics backend.** Importing Game Porting Toolkit replaced part of Wine's own DirectX 10 with a stub, so DirectX 10 games failed whichever backend they ran on. Silo no longer does that. If your Wine runtime was already affected, Silo offers to repair it (one download of about 250 MB).
- **A crashed game or Steam no longer leaves its bottle "in use".** Moving bottles, installing an update, and removing a game were refused until a restart.
- **Steam libraries on other drives show up.** Games installed to a second Steam library (for example an external drive added in Steam's Storage settings) now appear in Silo and start with Steam's own launch options.
- **Non-Steam games show their own icon** (extracted from the game's `.exe`), instead of the generic controller.
- **Library:**
  - Steam and non-Steam games share one alphabetical list, with an All / Steam / Non-Steam filter.
  - Tiles show the whole Steam artwork instead of a cropped strip, and it's kept on disk, so the library looks right offline.
  - The Open Steam button carries the Steam logo and shows that Steam is starting.
  - Settings gets a badge when an update is available.
- **Game Controllers** (Wine's controller panel) is now in every game's menu and in Settings, including for non-Steam games.
- **Silo now draws in macOS 27's current design.** It used to report an old SDK, so macOS showed it in the older compatibility look.
- **Smaller fixes:**
  - Silo keeps each game's last five launch logs.
  - A game that logs a lot no longer makes Silo use a full CPU core.
  - A Game Porting Toolkit install deleted outside Silo is no longer treated as ready.
  - Starting Silo from Terminal no longer passes debugging variables to games, which could freeze GPTK games.
  - An interrupted first-time setup no longer leaves a second Steam running.

Many of these fixes come from [Dino0005's fork of Silo](https://github.com/Dino0005/Silo). Thank you!

---

Silo downloads its own Wine (built from CrossOver's FOSS source in CI) and imports Apple's GPTK from your `.dmg`. Runs on macOS 15+ on Apple Silicon. Gatekeeper: the build is ad-hoc signed, so right-click → **Open** on first launch (or `xattr -dr com.apple.quarantine Silo.app`).
