import GitBonsaiCore
import AppKit

/// Component tokens of the window chrome: tabs, toolbar, sidebar, the empty tab, empty panes, settings and the command bar.
@MainActor
extension Theme {
    enum Window {
        static let defaultSize = NSSize(width: 1440, height: 900)
        static let minimumSize = NSSize(width: 900, height: 520)
        /// Same as the compact title bar, so the tabs fill it.
        static let titleRow: CGFloat = 38
        /// Height of a macOS unified toolbar; its controls use the large control size.
        static let toolbar: CGFloat = 52
        static let statusBar: CGFloat = 28
        /// How far above the status bar the history starts to fade out.
        static let statusBarFade: CGFloat = 20
        /// How much of the history's ground covers the rows behind the status bar's texts.
        static let statusBarCover: CGFloat = 0.92
        /// How long a git command runs before the status bar shows it as running.
        static let runningCommandDelay: Duration = .milliseconds(200)
        static let columnHeader: CGFloat = 30
        /// The history between the two panels never gets narrower; below it the panels give way.
        static let historyMinimum: CGFloat = 380
        /// How much of the window ground tints the glass panels in dark, where untinted glass lets the history underneath show through.
        static let panelTintDark: CGFloat = 0.4
        /// Hover and menu-target rows on the glass panels: an ink wash, since an opaque surface matches the tinted glass in dark and nearly matches it in light.
        @MainActor static var panelRowHover: NSColor { Theme.ink.withAlphaComponent(Wash.hoverStrong) }
        /// How long a moved or resized window waits before its frame is saved.
        static let frameSaveDelay: Duration = .milliseconds(500)
        static let searchWidth: CGFloat = 260
    }

    /// Split buttons of the repository toolbar: actions with several variants.
    enum Toolbar {
        /// Width of the chevron part behind the divider.
        static let menuPart: CGFloat = 22
        static let chevronSize: CGFloat = 10
        static let dividerHeight: CGFloat = 16
        /// Divider and chevron of a disabled button fade about as far as its title.
        static let disabledAlpha: CGFloat = 0.4
        /// The search field gives way to the centred actions down to this width, still wide enough to read a short query.
        static let searchMinWidth: CGFloat = 96
    }

    enum Tabs {
        /// The tab row's ground, apart from the window background in both appearances, so the active tab, drawn in the window background, joins the toolbar below.
        @MainActor static let strip = Theme.dynamic(0xdcdcdc, 0x343437)
        /// Tabs sit at the bottom of the title row.
        static let height: CGFloat = 34
        static let radius = Radius.md
        static let titleInset: CGFloat = 18
        static let closeSlot: CGFloat = 28
        /// Room for the warning sign before the name of a tab that could not be opened.
        static let failedSlot = Icon.small + Space.s
        static let closeButton = Icon.regular
        static let closeGlyphInset: CGFloat = 3.5
        static let width: ClosedRange<CGFloat> = 96...240
        /// Narrowest a tab gets when many share the row.
        static let compressedWidth: CGFloat = 56
        static let newTabSlot: CGFloat = 40
        static let newTabGap: CGFloat = 6
        static let newTabButton = NSSize(width: 28, height: 24)
        static let separatorInset: CGFloat = 7
        static let hoverInset = NSSize(width: 3, height: 4)
        static let hoverRadius: CGFloat = 7

        /// The light over a tab whose repository fetches.
        enum Glow {
            /// Warm amber in both; a little deeper with stronger alphas in light mode, where a pale amber washes out against the light tab, but not so deep that it turns red.
            @MainActor static let colour = Theme.dynamic(0xee9b30, 0xffb547)
            static let glowAlpha = (light: CGFloat(0.7), dark: CGFloat(0.42))
            static let rimAlpha = (light: CGFloat(1), dark: CGFloat(0.95))
            static let rimWidth: CGFloat = 1.5
            /// How far below the tab's top edge the glow is brightest.
            static let drop: CGFloat = 6
            /// Reach downwards from the brightest point, as a share of the rest of the tab's height.
            static let reach: CGFloat = 0.95
            /// The light comes as a dim, wide base and a bright, narrow head that moves with the fetch: the base's strength as a share of `glowAlpha`, and the head's radius as a share of the tab's width and of `reach`.
            static let baseShare = (light: CGFloat(0.5), dark: CGFloat(0.7))
            static let headWidth: CGFloat = 0.34
            static let headReach: CGFloat = 0.8
            /// The head's strength as a multiple of `glowAlpha`, so it stands out against the base.
            static let headBoost = (light: CGFloat(0.9), dark: CGFloat(1.6))
            /// Slow enough that the glow rises from nothing instead of switching on; the fade-out shortens with the light that is left.
            static let fadeDuration: CFTimeInterval = 0.7

            /// How far the rim's light reaches along the outline from the head, as a share of the tab's width: far enough that the whole rim stays tinted wherever the head stands, brightest above it.
            static let rimReach: CGFloat = 1.1

            /// How the head follows the fetch's progress.
            enum Progress {
                /// Where the head stands at the start and at the end of a fetch, as shares of the tab's width.
                static let start: CGFloat = 0.12
                static let end: CGFloat = 0.88
                /// How long the head takes to reach a new progress value.
                static let glideDuration: CFTimeInterval = 0.25
                /// After this long without new progress the head pulses, so a hanging remote looks different from one that delivers.
                static let stallAfter: TimeInterval = 1
                /// The head's pulse while nothing moves: shallow, so it reads as waiting rather than as an alarm.
                static let pulseFaintest: CGFloat = 0.55
                static let pulsePeriod: CFTimeInterval = 1.2
                /// The head's sweep to the right when the fetch ends, before the glow fades out.
                static let sweepDuration: CFTimeInterval = 0.3
            }
        }
        static let closeRadius: CGFloat = 5
        /// Gap between the traffic lights and the first tab.
        static let afterTrafficLights: CGFloat = 14
    }

    /// Sidebar and detail panel beside the history: their dividers, collapsing and the toolbar toggles.
    enum Panels {
        /// Gap between a panel and the history; the panels float as glass, so it is never drawn.
        static let divider: CGFloat = 1
        /// How far beyond its gap a divider can be grabbed.
        static let grab: CGFloat = 4
        /// How long a panel takes to slide in or out.
        static let slideDuration: CFTimeInterval = 0.2
    }

    enum Sidebar {
        /// Width of a new window's sidebar, and what a double click on its divider goes back to.
        static let defaultWidth: CGFloat = 264
        static let widths: ClosedRange<CGFloat> = 200...480
        static let rowHeight: CGFloat = 26
        static let headerHeight: CGFloat = 30
        static let worktreeHeight: CGFloat = 44
        /// Inset of the row backgrounds from the sidebar edge.
        static let rowInset: CGFloat = 6
        /// Width of the expander and icon columns, and the step from one to the next.
        static let column = Icon.regular
        static let columnStep: CGFloat = 22
        static let slot = Icon.large
        static let textGap: CGFloat = 6
        static let folderIndent = Space.l
        static let dirtyDot: CGFloat = 7
        /// Centre lines of the two text lines of a worktree row, from its top.
        static let worktreeLines: (first: CGFloat, second: CGFloat) = (14, 31)
        /// The bonsai glyph of a worktree sits one point left of the icon column, so its pot lines up with the icons below.
        static let worktreeGlyphShift: CGFloat = 1
        static let minimumText: CGFloat = 10
        /// Room a remote's name keeps before its last fetch time gives way.
        static let remoteNameMinimum: CGFloat = 48
        /// Optical insets that give the glyphs in the grid the same visual weight.
        static let chevronInset: CGFloat = 2.5
        static let iconInset: CGFloat = 1
        /// The initial of a remote owner without picture.
        @MainActor static let avatarFont = NSFont.systemFont(ofSize: 7, weight: .semibold)
        static let expanderInset: CGFloat = 2
        static let plusInset: CGFloat = 4.5
        static let slotChevronInset = Space.xs
        static let slotInset: CGFloat = 2
    }

    enum Welcome {
        /// Width of one column of repositories; the folders each get one beside the pinned and recent repositories.
        static let columnWidth: CGFloat = 360
        static let columnGap = Space.xl
        /// Width of the title, actions and search in the middle of the page.
        static let headerWidth: CGFloat = 640
        /// Least space between the window edge and the columns before they scroll.
        static let sideMargin: CGFloat = 120
        /// Room above the title, so the page does not start right under the tabs.
        static let top: CGFloat = 72
        static let rowHeight: CGFloat = 46
        static let maximumRows = 8
        static let mark: CGFloat = 36
        static let textInset = Cell.leading
        static let rowRadius: CGFloat = 8
        /// The drag handle of a favourite: two columns of three dots, their diameter and spacing.
        static let handleDot: CGFloat = 2.5
        static let handleSpacing: CGFloat = 4
        /// Top and height of the name and folder lines in a list row.
        static let nameLine: (top: CGFloat, height: CGFloat) = (7, 17)
        static let folderLine: (top: CGFloat, height: CGFloat) = (25, 14)
        static let searchHeight: CGFloat = 32
        static let searchGap = Space.l
        static let listGap: CGFloat = 36
        static let captionHeight: CGFloat = 28
        /// Distance from the bottom of a section heading to its text's bottom, above the rule.
        static let captionBaseline: CGFloat = 6
        static let captionGap = Space.xs
        static let sectionGap = Space.xl
        static let messageHeight: CGFloat = 30
        static let messageTextOffset: CGFloat = 6
        /// The branch and the open mark on the right of a row.
        static let sideColumn: CGFloat = 120
        static let branchShift: CGFloat = 1
        static let worktreeIndent = Space.xl
        static let worktreeGlyph = Icon.small
    }

    /// A pane with nothing to show: a centred message over the bonsai drawing (`icons/empty-state-bonsai.svg`).
    @MainActor enum EmptyState {
        static let maximumTextWidth: CGFloat = 440
        static let lineSpacing = Space.xs
        static let titleGap = Space.s
        /// The message sits this far above the middle, where the eye expects it.
        static let lift = Space.xl
        /// The drawing fills this share of the pane height, anchored to the lower right corner.
        static let artHeightShare: CGFloat = 2.0 / 3.0
        /// … but never more than this share of the pane width, so it stays at the edge in narrow panes.
        static let artMaximumWidthShare: CGFloat = 0.42
        static let artInset = Space.xl
        /// Line widths in points, whatever the drawing's size: twigs and pads, branches, trunk.
        static let artStroke = Stroke.icon
        static let artBranchStroke = Stroke.strand
        static let artTrunkStroke: CGFloat = 3
        /// Ink at a whisper, so the drawing never competes with the message.
        static let art = dynamic(0x2a241e, 0xf1eae1, lightAlpha: 0.07, darkAlpha: 0.07)
    }

    /// Capsules on a control's corner, such as the commit counts on Pull and Push: opaque `sky` informs, `persimmon` warns of danger.
    @MainActor enum Badge {
        static let height: CGFloat = 16
        static let padding = Space.xs
        static let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        static let symbolSize: CGFloat = 8
        /// Larger counts read "99+".
        static let maximumCount = 99
        /// How far the badge reaches past the top and trailing edge of its control.
        static let overhang: CGFloat = 6
        static let onAccent = dynamic(0xffffff, 0x1e1a17)
    }

    enum Settings {
        /// Every section has this width, so switching sections only changes the window's height.
        static let width: CGFloat = 560
        /// Tallest a section gets before it scrolls; leaves room for the toolbar on a 13-inch display.
        static let maxHeight: CGFloat = 600
        /// Between the git path field and its button.
        static let columnSpacing = Space.s
        static let pathFieldWidth: CGFloat = 260
        static let appIcon = Icon.regular
        /// A signed-in account's picture beside its login.
        static let accountAvatar: CGFloat = 28
        @MainActor static let accountAvatarFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    }

    /// The command bar (⌘⇧P): a glass panel centred near the top of the window.
    enum CommandBar {
        static let width: CGFloat = 560
        /// Below the history header, or below the top of the content where a tab shows no history.
        static let topGap = Space.s
        static let padding = Space.s
        /// The list reaches closer to the edges than the field, so the selection wash lines up with it.
        static let listInset = Space.xs
        static let listGap = Space.xs
        static let rowHeight: CGFloat = 32
        static let rowPadding = Space.s
        static let maxVisibleRows = 10
        static let glyph = Icon.regular
        static let glyphGap = Space.s
        /// Between the title and the muted context, and before the shortcut.
        static let detailGap = Space.s
        /// The mode pill at the start of the field while a second list is open: glyph and the command's name on an ink wash.
        static let modeHeight: CGFloat = 22
        static let modeGlyph = Icon.small
        static let modePadding = Space.s
        static let modeGap = Space.xs
        /// Paper tint of the glass, about 60 % as the design language asks for system-level glass.
        static let glassTint: CGFloat = 0.6
    }
}
