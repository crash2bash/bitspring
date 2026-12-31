// Paths as the library has them: the folder a file is in, a folder's name, whether one folder is
// inside another, the file a CUE or SACD track reads. Nothing here knows the app (no tags, no
// UI language), so the folder tree and its tests can use it as it is (node --test).
//
// A backslash parts folders only in a Windows path (a drive's "D:\…", a share's "\\server\…"):
// on Linux, macOS or a phone it is a character like any other ("/Music/Live\Set.flac" is a file
// in /Music).

/** A Windows path: a drive letter, or a network share. */
const windowsPath = (path: string) => /^[A-Za-z]:([\\/]|$)/.test(path) || path.startsWith("\\\\");

/** Where the path's last separator is (-1 for none). */
function lastSeparator(path: string): number {
  const slash = path.lastIndexOf("/");
  return windowsPath(path) ? Math.max(slash, path.lastIndexOf("\\")) : slash;
}

export const folderParts = (path: string) => path.split(windowsPath(path) ? /[\\/]+/ : /\/+/).filter(Boolean);
export const folderName = (path: string) => folderParts(path).at(-1) ?? path;

/** The folder a path is in; a root ("/", a drive's "D:\") stays itself and keeps its separator. */
export function parentOf(path: string): string {
  const cut = lastSeparator(path);
  if (cut < 0) return path;
  if (cut === 0) return path[0];
  // ("D:\song.flac" is in "D:\", as "D:\Music" is: not in "D:", which is another place.)
  if (cut === 2 && /^[A-Za-z]:/.test(path)) return path.slice(0, 3);
  return path.slice(0, cut);
}

/** Whether `path` is `folder` or something inside it ("/a/bc" is not inside "/a/b"). */
export function isInside(path: string, folder: string): boolean {
  if (path === folder) return true;
  const win = windowsPath(folder);
  const f = (win ? /[\\/]$/ : /\/$/).test(folder) ? folder : folder + (win && folder.includes("\\") ? "\\" : "/");
  return path.startsWith(f);
}

/** The file a path reads: a CUE track's path ("…/Image.flac#cue:17266-39553") names its
 *  album's image file and its part of it, a SACD image's track its ISO file. */
export function filePath(p: string): string {
  return p.replace(/#cue:\d+-\d*$/, "").replace(/#sacd:\d+$/, "");
}

/** Whether a track is inside a zip or rar archive, by its path's spelling: one is listed as a
 *  file in a folder of the archive's name ("/Music/Album.zip/CD 1/01.flac"), which a folder with
 *  such a name looks like too (only the disk can tell them apart). */
export const inArchive = (path: string): boolean => /\.(zip|rar)[\\/]/i.test(filePath(path));

/** A track on the network: a media server's file (http://…) or one on a share (smb://…). */
export function isNetworkPath(path: string | null | undefined): boolean {
  return !!path && /^(http|smb):\/\//i.test(path);
}
