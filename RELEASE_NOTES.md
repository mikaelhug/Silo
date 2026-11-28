# Silo 0.7.1

- **Fewer crashes on DXMT and DXVK for games that check for DirectX 12.** Many games, Unreal Engine titles especially, test whether DirectX 12 is available before falling back to DirectX 11. On DXMT and DXVK that test could load the Game Porting Toolkit's DirectX 12, which doesn't work with those backends, and crash the game. Silo now switches DirectX 12 off for such a launch, so the game goes straight to DirectX 11. It only does this after checking that no file in the game's install needs DirectX 12 to load; when it can't be sure, it leaves things as they were.

---

Silo downloads its own Wine (built from CrossOver's FOSS source in CI) and imports Apple's GPTK from your `.dmg`. Runs on macOS 15+ on Apple Silicon. Gatekeeper: the build is ad-hoc signed, so right-click → **Open** on first launch (or `xattr -dr com.apple.quarantine Silo.app`).
