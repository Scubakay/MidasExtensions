# AI instructions

## Project

This repository contains standalone World of Warcraft addons that extend Midas Market. The current addon is `MidasAuctions`.

## Midas module API

- Before changing a module, read [`midas-module-reference.md`](midas-module-reference.md). It documents the supported Midas 1.4.0 module API and widget kit and is the project's API source of truth. Do not guess or invent Midas functions, fields, events, or widgets.
- Keep modules as separate addon folders with a `.toc` and Lua files. Register each module once at file load with `MidasAPI.RegisterModule` and declare its features there.
- Use only the public `MidasAPI` surface and `MidasAPI.UI` for Midas integration. Never access Midas saved variables, frames, or other internals, and never modify `MidasAPI`. Use the normal WoW addon API where appropriate.
- Gate optional or newer Midas APIs with `MidasAPI.Has("<feature>")`; feature names are listed in the module reference. Set `api` to the lowest API version required. Check `MidasAPI.UI.API_VERSION` in `Build` before relying on newer widget-kit functions.
- In each module `.toc`, declare `## Dependencies: Midas` and `## OptionalDeps: Midas_UI`. This ensures Midas loads first and places the UI addon in the right load order without making it mandatory.
- Follow the reference's callback rules: callbacks that only draw or read state must not change tabs; user actions may navigate. For delayed actions, use the `ui` instance bound to the module. Keep refresh, settings getters, and event handlers lightweight.
- Target WoW's Lua 5.1 runtime. Avoid newer Lua syntax and libraries, `require`, and filesystem access. Keep addon globals local except for uniquely named SavedVariables.
- Read SavedVariables only inside callbacks, after the game has loaded them. Handle a failed registration by reporting the returned error and field; Midas does not print refusals.
- A new addon folder requires a full game restart to be discovered; after editing files in an already loaded addon, `/reload` is sufficient.
- Respect the API's documented limits and text rules. Treat the module reference's version as explicit: verify compatibility before relying on newer Midas APIs.

## Repository changes

- Preserve the addon's existing behavior and supported client versions unless the task asks to change them.
- Keep changes focused, and update `README.md` or the module reference when setup or supported behavior changes.
- Do not add dependencies or build steps unless the task requires them. Do not run tests unless asked; there is no configured build or test workflow documented here.
