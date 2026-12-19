# Frontend design — 1.0.67

## Selected skill

The frontend workflow uses **UI/UX Pro Max v2.15.0**, pinned to upstream commit
`a38d04c3d5c298c851dbe5e6ee1965ee3de42cb5` (MIT).

- [Upstream release](https://github.com/nextlevelbuilder/ui-ux-pro-max-skill/releases/tag/v2.15.0)
- [Upstream skill directory](https://github.com/nextlevelbuilder/ui-ux-pro-max-skill/tree/v2.15.0/.claude/skills/ui-ux-pro-max)
- [Directory adoption snapshot](https://www.skills.sh/nextlevelbuilder/ui-ux-pro-max-skill/ui-ux-pro-max)

At selection on 2026-11-16 (Asia/Shanghai), the directory displayed about 453.3K
skill installs and 149.5K repository stars. These are adoption signals, not a
user satisfaction score. Anthropic frontend-design had higher overall adoption
but no equivalent Flutter-specific engineering guidance. This project keeps one
primary UI skill instead of importing React-only rules.

The full skill was installed separately with its data, scripts, references and
license. No executable skill dependency is added to the application.

## Product direction

DanbooruViewer is a content browsing tool whose content is artwork, so the
interface is designed to show it off and to be a pleasure to use, not only to
get out of the way. The visual identity ("Aurora") is an ink-dark and
lilac-light pair of Material 3 themes around a violet primary, with a sakura
pink → violet → sky cyan brand gradient reserved for the mark, the search
action, the greeting, empty states and selection. Shapes are generous: pill
buttons and chips, 14-pixel tiles, 20-pixel cards, 28-pixel sheets. System
fonts are kept, with heavier weights for hierarchy. Filtering stays
predictable, feedback stays local to the operation, and controls remain usable
with a mouse, keyboard or touch.

The owner asked for this direction on 2026-12-17 in place of the earlier flat,
teal, low-decoration brief. That brief's behavior rules (responsive
breakpoints, chrome collapsing, request handling, accessibility) still apply
and are described below; its palette and "no decoration" rule do not.

Flutter 3.38.9 remains the project runtime, and no runtime dependency or
remote font was added for the redesign.

## Components and layout

| Component | Responsibility |
| --- | --- |
| `GallerySearchPanel` | Full-width labeled input, tag chips, rating filters, completion suggestions and reset |
| `GallerySectionHeader` | Result count, refresh and a visible multi-select entry |
| `GalleryRequestFeedback` | Recoverable request errors next to the retained gallery |
| `GalleryGrid` | Shared lazy image grid and optional pull-to-refresh |
| `GalleryEmptyState` | Scrollable loading, empty and failed states with an optional action |
| `FloatingSuggestionsField` | OverlayPortal-anchored floating completion list sharing `TextFieldTapRegion` without nested header scrollables |
| `PostThumbnailTile` | Pointer/keyboard interaction and selection semantics, including missing previews |

At available widths below 840 logical pixels (after horizontal safe-area
insets), search starts above the gallery with compact
padding and a single-line results toolbar. Its height is bounded and it can
scroll independently when the keyboard or large system text leaves little room.
After 64 logical pixels of downward gallery travel, the search panel and results
toolbar collapse; 32 pixels of upward travel, or returning to the top, restores
them. Direction changes reset the travel threshold to prevent flicker. The
existing app bar keeps a 48-pixel search toggle, collection/settings actions,
and a summary of the committed query and visible count while collapsed. The
toggle reveals controls without resetting the gallery or opening the keyboard.
Manual pagination shares the results toolbar instead of occupying a separate
fixed row. Request errors remain visible even while controls are collapsed.

Search drafts and tag chips survive both transitions. The gallery preserves its
scroll offset while it remains within the new layout's valid range. If expanding
the viewport reduces the maximum offset below the old position, Flutter clamps
the gallery to its new end. Only the
gallery's user scrolling affects the header; scrolling suggestions, filters or
selected tags does not. Text input, completion interactions and keyboard focus
within controls keep them visible. Ctrl/Cmd+F first reveals the editor, then
focuses it. Hidden controls are excluded from pointer, keyboard and accessibility
interaction. Reduced-motion preferences disable the transition; accessible
navigation keeps automatic hiding off and retains the explicit toggle.

At 840 pixels and wider there is no sidebar. Search and every filter share one
command bar above the gallery: the search field on the left (36% of the width,
260–460 pixels), then the site and rating chips, with selected tags on a
second line. The gallery takes the full window width. The wide layout is the
same widget tree as the narrow one, only it never collapses, so resizing keeps
the gallery state. Its header names what is shown — the committed query, or a
time-of-day greeting when there is none — and shares a bounded scrollable
region with the error area so short windows keep a visible image grid.

The first load shows `GallerySkeleton`, a pulsing waterfall of tinted tiles in
the shape of the gallery, instead of a message and a progress bar. It is
announced to assistive technology as `正在加载作品`.

Post detail pages use a unified `CustomScrollView` in portrait so aspect-ratio
media (`30%`–`68%` viewport height) scrolls naturally with Booru 5-category
semantic tag chips (WCAG AA+ `>= 4.5:1` contrast in light and dark themes),
without per-chip overflow buttons. Single-tapping a tag opens a standalone
search (preventing accidental Danbooru anonymous 2-tag `HTTP 422` collisions),
while long-press, secondary click, or keyboard context-menu (`ContextMenu` /
`Shift+F10`) opens the full tag sheet (`单独搜索` / `加入当前搜索` / copy /
favorite / block). Tag display localization defaults to `中文 → 日文 → 英文`
(`zhThenJa`) and is configurable in Settings. Full-screen media supports
horizontal `PageView` swiping (locked while zoomed in), tap-to-toggle chrome,
and stationary long-press action menus (with Android hold-and-drag >12px for
cross-app drag).

Long removable tags have a bounded single-line label. Activating the chip opens
a scrollable, selectable full value. This supports keyboard and touch users as
well as pointer tooltips. Native controls provide focus and press feedback;
actions have labels/tooltips and collection removal buttons have 48-pixel hit
areas. SafeArea protects bottom controls.

## Visual tokens and shared feedback

`AppSpacing`, `AppRadius` and `AppMotion` in `lib/app_theme.dart` hold the
spacing scale, corner radii and motion timings; new layout code uses them
instead of literal numbers. Buttons, dialogs, bottom sheets, popup menus and
snack bars are themed once in `AppTheme` so pages do not restyle them locally.
`BrandMark` and `BrandGradientMask` apply the brand gradient.

## Gallery

`GalleryGrid` is a waterfall: `GalleryMasonryDelegate` gives each tile its
post's width-to-height ratio (bounded to 0.56–1.6 by
`galleryTileAspectRatio`) and places it in the shortest column. It is a
`SliverGridDelegate`, so the grid is still a lazy `GridView`; posts without
dimensions are square and reproduce the old regular grid. Tile tops are
non-decreasing in index order, which is what lets the layout binary search the
visible range.

A loading tile shows a stable pastel tint derived from its hero tag, so a page
of loading posts reads as a colored mosaic rather than a wall of spinners; the
image then fades in. Tiles rise and fade in with a small staggered delay,
shrink slightly while pressed, and shrink further with a gradient check when
selected. Tiles created during a fast fling skip the entrance so the gallery
never looks empty while moving, and all of it is disabled under reduced
motion. The tile's `Semantics` wraps the animation, so it is described to
assistive technology from its first, still transparent, frame.

Danbooru grid thumbnails use the `360x360` media variant when the API provides
it (`Post.thumbnailUrl`). It is session-only and is not written to stored
collections. A back-to-top button appears after about one screen of scrolling;
it is excluded from pointer, focus and semantics while hidden. The sidebar
greets by time of day (`galleryGreeting`).

## Detail page atmosphere

The detail page is immersive: there is no app bar. The media runs to the top
edge of the screen, and back, save, favorite and share float over it as dark
glass buttons. The post number is the headline of an info sheet whose rounded
edge overlaps the bottom of the media. As the sheet scrolls up the floating
bar fades to a solid surface; until it is solid, taps between the buttons fall
through to the media. `_SliverRevealInset` reports the bar's height to the
viewport as an obstruction, so scrolling a tag into view — by focus traversal
or `ensureVisible` — stops below the bar rather than underneath it.

The area behind the media shows a blurred, dimmed copy of the post's preview
(`_AmbientBackdrop`), cross-fading between posts, so each artwork colors its
own page. Adding a favorite bounces the heart and throws a ring of
brand-colored sparks; a saved state that merely finished loading does not
celebrate. The favorite color is a fixed warm pink.

Collection tabs are pill-shaped, and the blocklist status is a tonal banner.

Controls drawn on top of artwork (`AppTheme.mediaScrim` / `onMediaScrim`) stay
dark with light content in both themes: the media behind them can be any color,
so theme surfaces would not guarantee contrast.

Tag category names and their display order come from
`AppTheme.categoryDisplayName` and `AppTheme.tagCategoryOrder`. Completion
groups, favorite tag filters, detail sections and palette badges all read them.
Copyright is shown as `版权`, since `作品` already means a post across the app.

`PostThumbnailTile` draws hover, keyboard-focus and press feedback as a layer
above the image; ink painted on the tile's Material is hidden by the opaque
thumbnail. A keyboard-focused tile also takes the selected border. Video,
ugoira and GIF originals carry a small corner badge, exposed to assistive
technology as the tile's semantic value. Detail pages list the size, rating and
file type the record provides as non-interactive pills above the tag sections.

Settings are grouped into appearance and tags, network, and collection backup.
The appearance setting (`ThemePreferences`, key `theme_mode_v1`) chooses
system, light or dark; it is a device preference and is not part of collection
backups. Reloading the collection page after its first successful read keeps
the grids mounted under a thin progress bar, so removing a favorite no longer
resets the scroll position. Hidden full-screen chrome is excluded from pointer,
focus and accessibility interaction and honors reduced motion, matching
`GalleryChromeRegion`; the page keeps keyboard focus so Esc and the arrow keys
still work.

## Request behavior

- Submitting a query, choosing a tag or changing a rating creates a new request
  generation. Results from older generations are ignored.
- Pagination and refresh use the committed query snapshot. Editing an
  unsubmitted draft cannot change the query used for the visible gallery.
- A successful empty response displays an empty state. HTTP/network/time-out
  failures display a separate error state with a retry action.
- Refresh keeps the old posts visible while loading. A refresh failure retains
  those posts and pagination state; a successful empty refresh clears them.
- A failed next page keeps current posts and the previous page number. Automatic
  scroll loading pauses until the user retries, and retry requests the same page.
- Ctrl/Cmd+F focuses search. Escape first dismisses search suggestions/focus and
  then, on the next press, exits multi-select. Input drafts remain intact.
- Search inputs and their completion lists share a TextFieldTapRegion so mouse
  pointer-down does not remove a suggestion before pointer-up selects it.

## Verification scope

Widget regressions cover failed requests and recovery, request ordering, query
snapshot isolation, short-list refresh, keyboard behavior, no-preview media
interaction, collection filtering, mouse completion and long labels at 200%
text. Layout cases include 375×812, 320×300 and 1440×900, with both light and dark
themes. Existing completion, metadata migration and media lifecycle tests remain
part of the suite. These are automated checks, not an Android physical-device
latency measurement.
