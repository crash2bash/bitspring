<script lang="ts">
  import { i18n, LOCALES, t } from "./i18n.svelte";
  import { checkUpdates, updates } from "./updates.svelte";
  import { api, errorText, inTauri, isAndroid, isIOS, isLinux } from "./api";
  import { packUi } from "./uiBackup";
  import { hasRemote, loadRemote, newAddress, remote, setRemote } from "./remote.svelte";
  import { look, LOOKS } from "./look.svelte";
  import { lyricsPrefs } from "./lyricsPrefs.svelte";
  import { marks } from "./marks.svelte";
  import { liquidPill } from "./liquid";
  import { openUrl } from "@tauri-apps/plugin-opener";
  import { tick, untrack } from "svelte";
  import { libTabs, moved, storedTabs, withShown, type LibView } from "./libTabs";
  import { libraryTabs } from "./libraryTabs.svelte";

  let {
    fades,
    onfades,
    crossfade,
    oncrossfade,
    folderPlayOn,
    onfolderplayon,
    playOnPlug,
    onplayonplug,
    onclose,
  }: {
    /** Pause, seek and stop fade over a few milliseconds. */
    fades: boolean;
    onfades: (on: boolean) => void;
    /** Seconds tracks of different albums cross into each other over; 0 = off. */
    crossfade: number;
    oncrossfade: (secs: number) => void;
    /** A queue started in the Folders section goes on with the next folder. */
    folderPlayOn: boolean;
    onfolderplayon: (on: boolean) => void;
    /** Paused music starts playing on a DAC plugged in (Linux). */
    playOnPlug: boolean;
    onplayonplug: (on: boolean) => void;
    /** Back to the screen the settings were opened from. */
    onclose: () => void;
  } = $props();

  /** The lengths offered (the backend takes anything else to the nearest of them). */
  const CROSSFADES = [2, 4, 6, 8, 12];
  /** The length last picked: what the switch brings back. */
  let crossfadeLen = $state(untrack(() => (CROSSFADES.includes(crossfade) ? crossfade : 6)));
  function pickCrossfade(secs: number) {
    crossfadeLen = secs;
    oncrossfade(secs);
  }

  // ---- Library tabs: each shown or hidden, in the listener's order (libTabs.ts) --------------
  const tabs = $derived(libraryTabs.value);
  /** One tab is left in the row: it stays. */
  const lastShown = $derived(tabs.filter((tab) => tab.shown).length <= 1);
  const defaultTabs = $derived(storedTabs(tabs).join() === storedTabs(libTabs(null)).join());
  /** Moves `view` up or down; the key pressed keeps the focus on the moved row, or hands it to
   *  the other one where the row can go no further. */
  async function moveTab(view: LibView, by: -1 | 1, e: MouseEvent) {
    const key = e.currentTarget as HTMLButtonElement;
    const keys = [...(key.parentElement?.querySelectorAll<HTMLButtonElement>("button.move") ?? [])];
    libraryTabs.value = moved(tabs, view, by);
    await tick();
    (key.disabled ? keys.find((k) => !k.disabled) : key)?.focus();
  }

  const SITE = "https://bitspring.app";
  // In the browser, not in the app's own webview. Outside Tauri (the mock in a browser) the
  // plain link does the job.
  function openSite(e: MouseEvent) {
    if (!inTauri) return;
    e.preventDefault();
    openUrl((e.currentTarget as HTMLAnchorElement).href).catch(() => {});
  }

  // The phone remote is switched on here. Right then its code is shown large, to scan at
  // once; after that it lives under the phone icon in the header.
  $effect(() => {
    loadRemote();
    return () => {
      remote.fresh = false;
    };
  });

  // ---- Backup: every setting to a file, and back (settings_backup.rs, uiBackup.ts) ----------
  /** What the last save or read said: a name saved to, or why it failed (kept as a key and its
   *  one value, so it is shown in the language of the moment). */
  let backupNote = $state<{ key: string; value: string } | null>(null);
  /** A backup read and waiting for the listener's yes: where it is and the version that saved it. */
  let backupPending = $state<{ path: string; version: string } | null>(null);
  let backupBusy = $state(false);
  /** Settings → Backup, where the core offers it: not on Windows, where the native app (with a
   *  backup of its own) replaced the page, nor on the phones (theirs too). Hidden until it says. */
  let hasBackup = $state(false);
  if (!isIOS && !isAndroid)
    api.settingsBackupAvailable().then(
      (yes) => (hasBackup = yes),
      () => {},
    );

  async function saveBackup() {
    backupNote = null;
    backupPending = null;
    try {
      // (The system's save dialog, where the listener chooses: a backup inside the app's own
      // folders would go with the app.)
      const today = new Date().toISOString().slice(0, 10);
      let path: string | null = `BitSpring settings ${today}.json`;
      if (inTauri) {
        const { save } = await import("@tauri-apps/plugin-dialog");
        path = await save({ defaultPath: path, filters: [{ name: "JSON", extensions: ["json"] }] });
      }
      if (!path) return;
      backupBusy = true;
      const name = await api.settingsBackupSave(path, packUi(localStorage));
      backupNote = { key: "settings.backupSaved", value: name };
    } catch (e) {
      backupNote = { key: "settings.backupFailed", value: errorText(e) };
    } finally {
      backupBusy = false;
    }
  }

  async function openBackup() {
    backupNote = null;
    backupPending = null;
    try {
      let path: string | null = "/home/me/BitSpring settings.json";
      if (inTauri) {
        const { open } = await import("@tauri-apps/plugin-dialog");
        // (Any file: one sent over a messenger or kept in the cloud may have lost its ".json".)
        const picked = await open({ multiple: false });
        path = typeof picked === "string" ? picked : null;
      }
      if (!path) return;
      backupBusy = true;
      const info = await api.settingsBackupOpen(path);
      if (info) backupPending = { path, version: info.app };
      else backupNote = { key: "settings.backupNotOne", value: "" };
    } catch (e) {
      backupNote = { key: "settings.backupFailed", value: errorText(e) };
    } finally {
      backupBusy = false;
    }
  }

  /** The chosen backup in place of the current settings: at the next start, which follows at once. */
  async function restoreBackup() {
    const p = backupPending;
    if (!p) return;
    backupBusy = true;
    try {
      await api.settingsBackupRestore(p.path);
      // (In the app it doesn't come back: it starts again. The browser's stand-in does.)
      if (!inTauri) location.reload();
    } catch (e) {
      backupPending = null;
      backupNote = { key: "settings.backupFailed", value: errorText(e) };
      backupBusy = false;
    }
  }

  function onKey(e: KeyboardEvent) {
    if (e.key !== "Escape" || e.defaultPrevented) return;
    // A select closes its own list on Escape; an open popover in the header (enhancers, the
    // output, the phone remote) takes this press for itself.
    if ((e.target as HTMLElement).tagName === "SELECT" || document.querySelector(".app > header [role='dialog']")) return;
    onclose();
  }
</script>

<svelte:window onkeydown={onKey} />

<!-- One sheet, read top to bottom: what a group is about on the left, its settings on the
     right — the way a device's panel names a row of controls. -->
<div class="settings">
  <div class="sheet">
    <h1>{t("settings.label")}</h1>

    <section aria-labelledby="set-playback">
      <h2 id="set-playback">{t("settings.playback")}</h2>
      <div class="rows">
        <div class="row">
          <div class="what">
            <label for="set-fades">{t("settings.fades")}</label>
            <p class="help">{t("settings.fadesHelp")}</p>
            <!-- The brass lamp is the app's mark for an untouched signal: here it says what
                 this switch leaves alone. -->
            <p class="signal"><i aria-hidden="true"></i>{t("settings.fadesSignal")}</p>
          </div>
          <span class="switch">
            <input id="set-fades" type="checkbox" role="switch" checked={fades} onchange={(e) => onfades(e.currentTarget.checked)} />
            <span class="knob" aria-hidden="true"></span>
          </span>
        </div>
        <div class="row">
          <div class="what">
            <label for="set-crossfade">{t("settings.crossfade")}</label>
            <p class="help">{t("settings.crossfadeHelp")}</p>
            <p class="signal"><i aria-hidden="true"></i>{t("settings.crossfadeSignal")}</p>
          </div>
          <span class="switch">
            <input
              id="set-crossfade"
              type="checkbox"
              role="switch"
              checked={crossfade > 0}
              onchange={(e) => oncrossfade(e.currentTarget.checked ? crossfadeLen : 0)}
            />
            <span class="knob" aria-hidden="true"></span>
          </span>
        </div>
        {#if crossfade > 0}
          <div class="row">
            <div class="what"><span id="set-crossfade-len">{t("settings.crossfadeLength")}</span></div>
            <div class="seg" role="radiogroup" aria-labelledby="set-crossfade-len" use:liquidPill={crossfade}>
              {#each CROSSFADES as s (s)}
                <button role="radio" aria-checked={crossfade === s} class:sel={crossfade === s} onclick={() => pickCrossfade(s)}>
                  {t("settings.crossfadeSecs", { n: s })}
                </button>
              {/each}
            </div>
          </div>
        {/if}
        <div class="row">
          <div class="what">
            <label for="set-play-on">{t("settings.folderPlayOn")}</label>
            <p class="help">{t("settings.folderPlayOnHelp")}</p>
          </div>
          <span class="switch">
            <input id="set-play-on" type="checkbox" role="switch" checked={folderPlayOn} onchange={(e) => onfolderplayon(e.currentTarget.checked)} />
            <span class="knob" aria-hidden="true"></span>
          </span>
        </div>
        <!-- (The macOS 12 and 13 app doesn't hear of a DAC plugged in.) -->
        {#if isLinux}
          <div class="row">
            <div class="what">
              <label for="set-play-on-plug">{t("settings.playOnPlug")}</label>
              <p class="help">{t("settings.playOnPlugHelp")}</p>
            </div>
            <span class="switch">
              <input id="set-play-on-plug" type="checkbox" role="switch" checked={playOnPlug} onchange={(e) => onplayonplug(e.currentTarget.checked)} />
              <span class="knob" aria-hidden="true"></span>
            </span>
          </div>
        {/if}
      </div>
    </section>

    <section aria-labelledby="set-appearance">
      <h2 id="set-appearance">{t("settings.appearance")}</h2>
      <div class="rows">
        <div class="row">
          <div class="what"><label for="set-language">{t("settings.language")}</label></div>
          <select id="set-language" value={i18n.pref} onchange={(e) => (i18n.pref = e.currentTarget.value)}>
            <option value="auto">{t("settings.system", { name: i18n.system.name })}</option>
            {#each LOCALES as l (l.code)}
              <option value={l.code} lang={l.tag} dir={l.dir}>{l.name}</option>
            {/each}
          </select>
        </div>
        <div class="row">
          <div class="what"><span id="set-look">{t("settings.look")}</span></div>
          <div class="seg" role="radiogroup" aria-labelledby="set-look" use:liquidPill={look.value}>
            {#each LOOKS as l (l)}
              <button role="radio" aria-checked={look.value === l} class:sel={look.value === l} onclick={() => (look.value = l)}>
                {t(l === "glass" ? "settings.lookGlass" : "settings.lookClassic")}
              </button>
            {/each}
          </div>
        </div>
        <div class="row">
          <div class="what">
            <label for="set-ratings">{t("settings.ratings")}</label>
            <p class="help">{t("settings.ratingsHelp")}</p>
          </div>
          <span class="switch">
            <input id="set-ratings" type="checkbox" role="switch" checked={marks.ratings} onchange={(e) => (marks.ratings = e.currentTarget.checked)} />
            <span class="knob" aria-hidden="true"></span>
          </span>
        </div>
      </div>
    </section>

    <section aria-labelledby="set-tabs">
      <h2 id="set-tabs">{t("settings.libTabs")}</h2>
      <div class="rows">
        <p class="help lead">{t("settings.libTabsHelp")}</p>
        <ul class="tabs" aria-labelledby="set-tabs">
          {#each tabs as tab, i (tab.view)}
            {@const name = t(`lib.${tab.view}`)}
            <li class:off={!tab.shown}>
              <span class="switch">
                <input
                  id="set-tab-{tab.view}"
                  type="checkbox"
                  role="switch"
                  checked={tab.shown}
                  disabled={tab.shown && lastShown}
                  onchange={(e) => (libraryTabs.value = withShown(tabs, tab.view, e.currentTarget.checked))}
                />
                <span class="knob" aria-hidden="true"></span>
              </span>
              <label for="set-tab-{tab.view}">{name}</label>
              <button class="move" onclick={(e) => moveTab(tab.view, -1, e)} disabled={i === 0} aria-label={t("settings.libTabUp", { name })} title={t("settings.libTabUp", { name })}>
                <svg width="12" height="8" viewBox="0 0 12 8" aria-hidden="true"><path d="M1 7l5-5 5 5" fill="none" stroke="currentColor" stroke-width="1.6" /></svg>
              </button>
              <button class="move" onclick={(e) => moveTab(tab.view, 1, e)} disabled={i === tabs.length - 1} aria-label={t("settings.libTabDown", { name })} title={t("settings.libTabDown", { name })}>
                <svg width="12" height="8" viewBox="0 0 12 8" aria-hidden="true"><path d="M1 1l5 5 5-5" fill="none" stroke="currentColor" stroke-width="1.6" /></svg>
              </button>
            </li>
          {/each}
        </ul>
        <button class="quiet reset" onclick={() => (libraryTabs.value = libTabs(null))} disabled={defaultTabs}>{t("settings.libTabsReset")}</button>
      </div>
    </section>

    <section aria-labelledby="set-network">
      <h2 id="set-network">{t("settings.network")}</h2>
      <div class="rows">
        <div class="row">
          <div class="what">
            <label for="set-lyrics">{t("lyrics.setting")}</label>
            <p class="help">{t("lyrics.settingHelp")}</p>
          </div>
          <span class="switch">
            <input id="set-lyrics" type="checkbox" role="switch" checked={lyricsPrefs.online} onchange={(e) => (lyricsPrefs.online = e.currentTarget.checked)} />
            <span class="knob" aria-hidden="true"></span>
          </span>
        </div>
        {#if hasRemote && remote.status}
          {@const r = remote.status}
          <div class="row">
            <div class="what">
              <label for="set-remote">{t("remote.setting")}</label>
              <p class="help">{t("remote.help")}</p>
              {#if r.error}<p class="help err">{t("remote.failed", { error: r.error })}</p>{/if}
              {#if r.enabled && r.url && !remote.fresh}<p class="help where">{t("remote.where")}</p>{/if}
              {#if r.enabled && r.url}
                <p class="help">{t("remote.api")} <a href={`${SITE}/api/`} onclick={openSite}>{t("remote.apiLink")}</a></p>
              {/if}
            </div>
            <span class="switch">
              <input id="set-remote" type="checkbox" role="switch" checked={r.enabled} onchange={(e) => setRemote(e.currentTarget.checked)} />
              <span class="knob" aria-hidden="true"></span>
            </span>
          </div>
          {#if r.enabled && r.url && remote.fresh}
            <div class="pairing">
              <!-- Our own SVG, made by the app from the address. -->
              <div class="qr" aria-hidden="true">{@html r.qr}</div>
              <div class="address">
                <p class="scan">{t("remote.scan")}</p>
                <p class="url">{r.url}</p>
                <button class="quiet" onclick={newAddress}>{t("remote.newAddress")}</button>
                <p class="help">{t("remote.newHelp")}</p>
                <p class="help">{t("remote.where")}</p>
              </div>
            </div>
          {/if}
        {/if}
      </div>
    </section>

    {#if hasBackup}
      <section aria-labelledby="set-backup">
        <h2 id="set-backup">{t("settings.backup")}</h2>
        <div class="rows">
          <!-- Each row's name is its action: the save dialog, the open dialog. -->
          <div class="row">
            <div class="what">
              <button class="quiet action" onclick={saveBackup} disabled={backupBusy}>{t("settings.backupSave")}</button>
              <p class="help">{t("settings.backupSaveHelp")}</p>
            </div>
          </div>
          <div class="row">
            <div class="what">
              <button class="quiet action" onclick={openBackup} disabled={backupBusy || !!backupPending}>{t("settings.backupRestore")}</button>
              {#if backupPending}
                <p class="help confirm">{t("settings.backupConfirm", { version: backupPending.version || "?" })}</p>
                <div class="confirm-keys">
                  <button class="quiet primary" onclick={restoreBackup} disabled={backupBusy}>{t("settings.backupRestoreNow")}</button>
                  <button class="quiet" onclick={() => (backupPending = null)} disabled={backupBusy}>{t("pl.cancel")}</button>
                </div>
              {/if}
              {#if backupNote}
                <p class="help" class:err={backupNote.key !== "settings.backupSaved"}>
                  {backupNote.key === "settings.backupSaved"
                    ? t(backupNote.key, { name: backupNote.value })
                    : backupNote.key === "settings.backupFailed"
                      ? t(backupNote.key, { detail: backupNote.value })
                      : t(backupNote.key)}
                </p>
              {/if}
            </div>
          </div>
        </div>
      </section>
    {/if}

    <section aria-labelledby="set-about">
      <h2 id="set-about">{t("settings.about")}</h2>
      <div class="rows">
        <div class="row">
          <div class="what">
            <span>BitSpring{#if updates.current}&nbsp;{updates.current}{/if}</span>
            {#if updates.enabled}
              {#if updates.update}
                <p class="help new">{t("upd.available", { version: updates.update.version })}</p>
              {:else if updates.upToDate}
                <p class="help">{t("upd.upToDate")}</p>
              {/if}
              {#if updates.error && !updates.update}<p class="help err">{updates.error}</p>{/if}
            {/if}
            <p class="help links">
              <a href={SITE} onclick={openSite}>bitspring.app</a>
              <a href={`${SITE}/privacy/`} onclick={openSite}>{t("about.privacy")}</a>
            </p>
          </div>
          {#if updates.enabled}
            {#if updates.update}
              {#if updates.dismissed === updates.update.version}
                <button class="quiet" onclick={() => (updates.dismissed = null)}>{t("upd.show")}</button>
              {/if}
            {:else}
              <button class="quiet" onclick={() => checkUpdates(true)} disabled={updates.checking}>
                {t(updates.checking ? "upd.checking" : "upd.check")}
              </button>
            {/if}
          {/if}
        </div>
      </div>
    </section>
  </div>
</div>

<style>
  .settings {
    flex: 1;
    min-height: 0;
    overflow-y: auto;
    overscroll-behavior: contain;
  }
  .sheet {
    /* The settings' own measure: a legend column, a reading column, and one width for the
       wide controls at its end. */
    --legend: 168px;
    --control: 208px;
    max-width: 780px;
    padding: 26px var(--gutter) 48px;
  }
  h1 {
    margin: 0 0 6px;
    font-family: var(--font-display);
    font-size: var(--t-xl);
    font-weight: 600;
    letter-spacing: 0.01em;
  }

  /* A group: its name in the legend column, its settings beside it, a rule above. */
  section {
    display: grid;
    grid-template-columns: var(--legend) minmax(0, 1fr);
    column-gap: 20px;
    padding: 20px 0 22px;
    border-top: 1px solid var(--slate-600);
  }
  h1 + section {
    margin-top: 16px;
  }
  h2 {
    margin: 0;
    font-family: var(--font-display);
    font-size: var(--t-md);
    font-weight: 600;
    letter-spacing: 0.02em;
    color: var(--mist);
    /* on the first row's baseline */
    line-height: 1.45;
  }
  .rows {
    display: flex;
    flex-direction: column;
    gap: 18px;
    min-width: 0;
  }
  .row {
    display: flex;
    align-items: flex-start;
    justify-content: space-between;
    gap: 12px 24px;
  }
  .what {
    flex: 1;
    min-width: 0;
    max-width: 46ch;
  }
  .what > label,
  .what > span {
    font-weight: 600;
  }
  .what > label {
    cursor: pointer;
  }
  .help {
    margin: 4px 0 0;
    font-size: var(--t-sm);
    line-height: 1.5;
    color: var(--mist);
  }
  .help.new {
    color: var(--porcelain);
  }
  .help.err {
    color: var(--alarm);
  }
  .help a {
    color: var(--porcelain);
    text-decoration: underline;
    text-decoration-color: var(--slate-500);
    text-underline-offset: 3px;
  }
  /* (The second goes under the first where a long translation leaves no room.) */
  .links {
    display: flex;
    flex-wrap: wrap;
    gap: 2px 16px;
  }
  .help a:hover {
    text-decoration-color: var(--porcelain);
  }

  /* What a switch leaves alone, under the app's lamp for an untouched signal. */
  .signal {
    display: flex;
    gap: 9px;
    margin: 8px 0 0;
    font-size: var(--t-sm);
    line-height: 1.5;
    color: var(--porcelain);
  }
  .signal i {
    flex: none;
    width: 7px;
    height: 7px;
    margin-top: 0.5em;
    border-radius: 50%;
    background: var(--brass);
    box-shadow: 0 0 8px var(--brass-glow);
  }

  /* On/off. Porcelain when on: brass and violet are kept for the signal. */
  .switch {
    position: relative;
    flex: none;
    display: block;
    width: 38px;
    height: 22px;
    margin-top: 1px;
  }
  .switch input {
    position: absolute;
    inset: 0;
    width: 100%;
    height: 100%;
    margin: 0;
    opacity: 0;
    cursor: pointer;
  }
  .knob {
    position: absolute;
    inset: 0;
    border-radius: 999px;
    background: var(--slate-800);
    border: 1px solid var(--slate-500);
    pointer-events: none;
    transition:
      background 120ms ease,
      border-color 120ms ease;
  }
  .knob::after {
    content: "";
    position: absolute;
    top: 3px;
    inset-inline-start: 3px;
    width: 14px;
    height: 14px;
    border-radius: 50%;
    background: var(--mist);
    transition:
      transform 140ms ease,
      background 120ms ease;
  }
  .switch input:checked + .knob {
    background: rgba(232, 237, 234, 0.16);
    border-color: var(--porcelain);
  }
  .switch input:checked + .knob::after {
    transform: translateX(16px);
    background: var(--porcelain);
  }
  :global([dir="rtl"]) .switch input:checked + .knob::after {
    transform: translateX(-16px);
  }
  .switch input:focus-visible + .knob {
    outline: 2px solid var(--porcelain);
    outline-offset: 2px;
  }

  .switch input:disabled {
    cursor: default;
  }
  .switch input:disabled + .knob {
    opacity: 0.45;
  }

  /* The library's tabs: the switch, the name, the two keys that move it. */
  .help.lead {
    margin: 0;
    max-width: 46ch;
  }
  .tabs {
    list-style: none;
    margin: 0;
    padding: 0;
  }
  .tabs li {
    display: flex;
    align-items: center;
    gap: 4px;
    min-height: 40px;
    border-bottom: 1px solid var(--slate-600);
  }
  .tabs label {
    flex: 1;
    min-width: 0;
    padding: 8px 10px;
    font-weight: 600;
    cursor: pointer;
  }
  .tabs .off label {
    color: var(--mist);
  }
  .tabs li:has(input:disabled) label {
    cursor: default;
  }
  .move {
    flex: none;
    display: grid;
    place-items: center;
    width: 32px;
    height: 32px;
    border-radius: 50%;
    color: var(--mist);
  }
  .move:hover:not(:disabled) {
    color: var(--porcelain);
    background: var(--slate-700);
  }
  .move:disabled {
    opacity: 0.35;
    cursor: default;
  }
  .reset {
    align-self: flex-start;
  }

  /* The wide controls — a list to pick from, a row of choices — are one size and one shape,
     so a column of them lines up on both edges. */
  select,
  .seg {
    flex: none;
    box-sizing: border-box;
    width: var(--control);
    height: 38px;
    border-radius: var(--r-md);
    border: 1px solid var(--slate-600);
    font-size: var(--t-sm);
  }
  select {
    --select-chevron: 34px;
    padding: 0 14px;
    background-color: var(--slate-800);
    background-position: right 13px center;
  }
  :global([dir="rtl"]) select {
    background-position: left 13px center;
  }
  :global(html[data-look="glass"]) select {
    border-radius: 999px;
    padding: 0 16px;
  }
  .seg {
    display: flex;
    padding: 3px;
    gap: 2px;
  }
  .seg button {
    flex: 1;
    display: grid;
    place-items: center;
    padding: 0 10px;
    border-radius: var(--r-md);
    color: var(--mist);
    white-space: nowrap;
  }
  .seg button:hover {
    color: var(--porcelain);
  }
  .seg button.sel {
    color: var(--porcelain);
    background: var(--slate-600);
  }
  :global(html[data-look="glass"]) .seg,
  :global(html[data-look="glass"]) .seg button {
    border-radius: 999px;
  }
  .quiet {
    flex: none;
    padding: 6px 12px;
    border-radius: var(--r-md);
    border: 1px solid var(--slate-500);
    font-size: var(--t-sm);
    white-space: nowrap;
  }
  .quiet:hover:not(:disabled) {
    border-color: var(--mist);
  }
  .quiet:disabled {
    color: var(--mist);
  }
  /* A row's name that is its action: as wide as its words, the help under it. */
  .quiet.action {
    font-weight: 600;
    white-space: normal;
    text-align: start;
  }
  .quiet.primary:not(:disabled) {
    border-color: var(--porcelain);
  }
  .confirm {
    color: var(--porcelain);
  }
  .confirm-keys {
    display: flex;
    flex-wrap: wrap;
    gap: 10px;
    margin-top: 10px;
  }

  /* The phone remote's way in: the code to scan, and the same address in words. */
  .pairing {
    display: flex;
    align-items: flex-start;
    gap: 18px;
  }
  .qr {
    flex: none;
    /* large: this is the moment to point a phone at it */
    width: 224px;
    padding: 12px;
    border-radius: var(--r-md);
    background: #fff;
    line-height: 0;
  }
  .qr :global(svg) {
    width: 100%;
    height: auto;
  }
  .address {
    min-width: 0;
    display: flex;
    flex-direction: column;
    align-items: flex-start;
  }
  .address .quiet {
    margin-top: 10px;
  }
  .scan {
    margin: 0 0 10px;
    font-weight: 600;
  }
  .help.where {
    color: var(--porcelain);
  }
  .url {
    margin: 0;
    font-size: var(--t-sm);
    color: var(--porcelain);
    user-select: all;
    -webkit-user-select: all;
    word-break: break-all;
  }

  @media (prefers-reduced-motion: reduce) {
    .knob,
    .knob::after {
      transition: none;
    }
  }

  /* A narrow window, a phone: the group's name above its settings. */
  @media (max-width: 1000px) {
    .sheet {
      --legend: 132px;
    }
  }
  @media (max-width: 700px), (max-height: 500px) {
    .sheet {
      padding: 18px 16px 32px;
    }
    section {
      grid-template-columns: 1fr;
      row-gap: 12px;
      padding: 16px 0 18px;
    }
    .pairing {
      flex-direction: column;
    }
    .move {
      width: 44px;
      height: 44px;
    }
  }
</style>
