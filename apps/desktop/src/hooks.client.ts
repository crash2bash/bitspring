// The page's first step, before SvelteKit loads its layout and with it anything that reads the
// settings (the language and the look are read as their modules load): a settings backup that
// the last start put in place leaves the page's own settings for it here (see uiBackup.ts).
// Only Tauri's own module and uiBackup.ts are loaded for it: api.ts reads the language.
import { invoke } from "@tauri-apps/api/core";
import { restoreUi } from "$lib/uiBackup";

export async function init() {
  if (!("__TAURI_INTERNALS__" in window)) return;
  try {
    // Taken once: the core lets go of it as it answers.
    const pending = await invoke<{ settings: unknown } | null>("settings_backup_take_ui");
    if (pending) restoreUi(localStorage, pending.settings);
  } catch {
    // (An engine without the command, or no room to write: the settings stay as they were.)
  }
}
