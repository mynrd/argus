import {
  ChangeDetectionStrategy,
  Component,
  HostListener,
  OnInit,
  computed,
  inject,
  signal,
} from '@angular/core';
import { DomSanitizer } from '@angular/platform-browser';
import { ArgusService } from '../core/argus.service';
import { renderMarkdown } from '../core/markdown';
import { BrowseEntry, BrowseListing, FolderFavourite, OpenWithApp } from '../core/models';

/** The entry the app picker is currently open for. */
interface PickerTarget {
  entry: BrowseEntry;
}

type PreviewKind = 'video' | 'audio' | 'image' | 'pdf' | 'markdown' | 'text';

/** The file being previewed in the browser, and what was loaded for it. */
interface Preview {
  entry: BrowseEntry;
  kind: PreviewKind;
  url: string;
  /** Text and markdown only, once loaded. */
  text?: string;
  html?: string;
  truncated?: boolean;
  loading?: boolean;
  failed?: boolean;
}

/** C:\foo\ and C:\foo are the same folder; C:\ stays C:\. */
function trimSlash(path: string): string {
  return path.length > 3 ? path.replace(/[\\/]+$/, '') : path;
}

const KINDS: Record<string, PreviewKind> = {};
const assign = (kind: PreviewKind, exts: string) => exts.split(' ').forEach((e) => (KINDS[e] = kind));
assign('video', 'mp4 webm mov m4v mkv ogv');
assign('audio', 'mp3 wav m4a ogg oga opus flac aac');
assign('image', 'png jpg jpeg gif webp bmp svg avif ico');
assign('pdf', 'pdf');
assign('markdown', 'md markdown');
assign(
  'text',
  'txt log json jsonl csv tsv xml yml yaml toml ini cfg conf env srt vtt html htm css scss js mjs cjs ts tsx jsx ' +
    'py cs csproj sln slnx ps1 psm1 sh bat cmd java kt go rs c h cpp hpp sql props targets lock gitignore gitattributes editorconfig',
);

/**
 * Browses the host's filesystem and hands a file or folder to an app on that machine.
 *
 * Everything here happens on the watched PC, not on the device holding the browser - this is the
 * only page where that distinction matters constantly, so paths are shown in full.
 */
@Component({
  selector: 'argus-explorer',
  changeDetection: ChangeDetectionStrategy.OnPush,
  templateUrl: './explorer.component.html',
  styleUrl: './explorer.component.scss',
})
export class ExplorerComponent implements OnInit {
  private readonly argus = inject(ArgusService);
  private readonly sanitizer = inject(DomSanitizer);

  protected readonly listing = signal<BrowseListing | null>(null);
  protected readonly roots = signal<BrowseEntry[]>([]);
  protected readonly apps = signal<OpenWithApp[]>([]);
  protected readonly picker = signal<PickerTarget | null>(null);
  protected readonly error = signal<string | null>(null);
  protected readonly loading = signal(false);
  protected readonly preview = signal<Preview | null>(null);
  protected readonly favourites = signal<FolderFavourite[]>([]);
  /** Edit mode for the favourites row: shows rename and remove on each one. */
  protected readonly editingFavourites = signal(false);

  /** Lower-cased favourite paths, for the star on the current folder and on folder rows. */
  private readonly favouritePaths = computed(
    () => new Set(this.favourites().map((f) => trimSlash(f.path).toLowerCase())),
  );

  protected readonly currentIsFavourite = computed(() => {
    const path = this.listing()?.path;
    return !!path && this.favouritePaths().has(trimSlash(path).toLowerCase());
  });
  /** Markdown shows rendered by default; this flips it to its source. */
  protected readonly markdownSource = signal(false);

  /** An iframe src must be a trusted resource URL; ours is always our own /api/file. */
  protected readonly pdfUrl = computed(() => {
    const p = this.preview();
    return p?.kind === 'pdf' ? this.sanitizer.bypassSecurityTrustResourceUrl(p.url) : null;
  });

  protected readonly entries = computed(() => this.listing()?.entries ?? []);
  protected readonly atRoot = computed(() => !this.listing()?.path);

  /** Only the apps that make sense for whatever the picker was opened on. */
  protected readonly pickerApps = computed(() => {
    const target = this.picker();
    if (!target) return [];

    return this.apps().filter((app) =>
      target.entry.isDirectory ? app.handlesFolders : app.handlesFiles,
    );
  });

  async ngOnInit(): Promise<void> {
    const [rootListing, apps, favourites] = await Promise.all([
      this.argus.explore(null),
      this.argus.openWithApps(),
      this.argus.folderFavourites(),
    ]);

    this.roots.set(rootListing.entries);
    this.apps.set(apps);
    this.favourites.set(favourites);
    this.listing.set(rootListing);
  }

  // ------------------------------------------------------------- favourites

  protected isFavourite(entry: BrowseEntry): boolean {
    return entry.isDirectory && this.favouritePaths().has(trimSlash(entry.path).toLowerCase());
  }

  protected async goFavourite(favourite: FolderFavourite): Promise<void> {
    await this.load(favourite.path);
  }

  /** The star next to the path: pins or unpins the folder being shown. */
  protected async toggleCurrentFavourite(): Promise<void> {
    const path = this.listing()?.path;
    if (!path) return;
    await this.setFavourite(path, !this.currentIsFavourite());
  }

  /** The star on a folder row. */
  protected async toggleEntryFavourite(entry: BrowseEntry, event: Event): Promise<void> {
    event.stopPropagation();
    await this.setFavourite(entry.path, !this.isFavourite(entry));
  }

  protected async removeFavourite(favourite: FolderFavourite, event: Event): Promise<void> {
    event.stopPropagation();
    await this.setFavourite(favourite.path, false);
  }

  protected async renameFavourite(favourite: FolderFavourite, event: Event): Promise<void> {
    event.stopPropagation();
    const name = window.prompt('Name for this favourite', favourite.name)?.trim();
    if (!name || name === favourite.name) return;
    const list = await this.argus.addFolderFavourite(favourite.path, name);
    if (list) this.favourites.set(list);
    else this.error.set('Could not rename the favourite.');
  }

  protected toggleEditFavourites(): void {
    this.editingFavourites.update((v) => !v);
  }

  private async setFavourite(path: string, on: boolean): Promise<void> {
    this.error.set(null);
    const list = on
      ? await this.argus.addFolderFavourite(path)
      : await this.argus.removeFolderFavourite(path);
    if (list) this.favourites.set(list);
    else this.error.set('Could not save the favourite.');
  }

  // ------------------------------------------------------------- navigation

  protected async open(entry: BrowseEntry): Promise<void> {
    if (entry.isDirectory) await this.load(entry.path);
    else await this.showPreview(entry);
  }

  protected async goUp(): Promise<void> {
    await this.load(this.listing()?.parent ?? null);
  }

  protected async goRoot(): Promise<void> {
    await this.load(null);
  }

  protected async refresh(): Promise<void> {
    await this.load(this.listing()?.path || null);
  }

  private async load(path: string | null): Promise<void> {
    this.loading.set(true);
    this.error.set(null);
    try {
      this.listing.set(await this.argus.explore(path));
    } finally {
      this.loading.set(false);
    }
  }

  // -------------------------------------------------------------- open with

  protected openPicker(entry: BrowseEntry, event: Event): void {
    event.stopPropagation();
    this.picker.set({ entry });
  }

  protected closePicker(): void {
    this.picker.set(null);
  }

  /** The plain Open button on a file: whatever Windows has associated with it. */
  protected async openDefault(entry: BrowseEntry, event: Event): Promise<void> {
    event.stopPropagation();
    await this.launch(entry, null);
  }

  protected async pickApp(app: OpenWithApp): Promise<void> {
    const target = this.picker();
    this.closePicker();
    if (target) await this.launch(target.entry, app.key);
  }

  private async launch(entry: BrowseEntry, app: string | null): Promise<void> {
    this.error.set(null);
    const result = await this.argus.openWith(entry.path, app);
    if (!result.started) this.error.set(result.reason ?? `Could not open ${entry.name}.`);
  }

  // ---------------------------------------------------------------- preview

  /** What the browser can show this file as, or null when only the PC can open it. */
  protected previewKind(entry: BrowseEntry): PreviewKind | null {
    if (entry.isDirectory) return null;
    const dot = entry.name.lastIndexOf('.');
    const ext = (dot >= 0 ? entry.name.slice(dot + 1) : entry.name).toLowerCase();
    return KINDS[ext] ?? null;
  }

  protected async showPreview(entry: BrowseEntry, event?: Event): Promise<void> {
    event?.stopPropagation();
    const kind = this.previewKind(entry);
    if (!kind) return;

    const base: Preview = { entry, kind, url: this.argus.fileUrl(entry.path) };
    if (kind !== 'text' && kind !== 'markdown') {
      this.preview.set(base);
      return;
    }

    this.preview.set({ ...base, loading: true });
    const loaded = await this.argus.fileText(entry.path);
    // The user may have closed it or moved on to another file while it loaded.
    if (this.preview()?.entry.path !== entry.path) return;

    if (!loaded) {
      this.preview.set({ ...base, failed: true });
      return;
    }
    this.preview.set({
      ...base,
      text: loaded.text,
      html: kind === 'markdown' ? renderMarkdown(loaded.text) : undefined,
      truncated: loaded.truncated,
    });
  }

  protected closePreview(): void {
    this.preview.set(null);
  }

  protected toggleMarkdownSource(): void {
    this.markdownSource.update((v) => !v);
  }

  /** Steps to the previous or next previewable file in this folder. */
  protected async stepPreview(delta: number): Promise<void> {
    const current = this.preview();
    if (!current) return;
    const files = this.entries().filter((e) => this.previewKind(e));
    const at = files.findIndex((e) => e.path === current.entry.path);
    const next = files[at + delta];
    if (next) await this.showPreview(next);
  }

  protected downloadUrl(entry: BrowseEntry): string {
    return this.argus.fileUrl(entry.path, true);
  }

  protected async openPreviewOnPc(): Promise<void> {
    const current = this.preview();
    if (current) await this.launch(current.entry, null);
  }

  @HostListener('document:keydown', ['$event'])
  protected onKey(event: KeyboardEvent): void {
    if (!this.preview()) return;
    if (event.key === 'Escape') this.closePreview();
    else if (event.key === 'ArrowLeft' && this.preview()?.kind !== 'video') void this.stepPreview(-1);
    else if (event.key === 'ArrowRight' && this.preview()?.kind !== 'video') void this.stepPreview(1);
  }

  protected extension(entry: BrowseEntry): string {
    if (entry.isDirectory) return '';
    const dot = entry.name.lastIndexOf('.');
    return dot > 0 ? entry.name.slice(dot + 1).toUpperCase() : '';
  }
}
