import SwiftUI
import Photos
import ImageIO
import LelvoCore

/// The first-run story (`docs/phase2/phase-1-onboarding.md`): one app for every photo, how it compares, what it does,
/// why it's private, and the person's own library. Five pages, no sign-in (D-008); every line comes from
/// `OnboardingCopy`, so storage kinds and paid plans appear only once they ship. Nothing here talks to a storage
/// provider or uploads anything.
///
/// Motion: one motion per page, played once, transforms and opacity only. Low Power Mode shortens it, Reduce Motion
/// shows the final frame. No `TimelineView`, blur, per-tile shadow or loop (spec, "Performance findings").
struct IntroView: View {
    @Binding var page: Int
    @Binding var photoStatus: PHAuthorizationStatus
    let finish: () -> Void

    @StateObject private var photos = IntroPhotos()
    @StateObject private var stats = LibraryStats()
    @StateObject private var recent = RecentPhotos()
    /// The page the pager rests on; follows `page` both ways.
    @State private var scrolled: Int?
    /// Pages whose motion has played; going back shows them still.
    @State private var played: Set<IntroStep> = []
    @State private var sheet: IntroSheet?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Accessibility text sizes: one column, no photos behind text, the fine print scrolls with the page.
    @Environment(\.dynamicTypeSize) private var typeSize

    private static let steps: [IntroStep] = [.hook, .privacy, .memories]
    private let copy = OnboardingCopy.current
    private var current: IntroStep { Self.steps.indices.contains(page) ? Self.steps[page] : .hook }
    private var motion: IntroMotion { IntroMotion(reduceMotion: reduceMotion) }
    private var hasAccess: Bool { photoStatus == .authorized || photoStatus == .limited }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            pager
            footer
        }
        .frame(maxWidth: Device.isMac ? 520 : 560)
        .frame(maxWidth: .infinity)
        .background { background }
        .background { arrowKeys }
        .tint(Color.brandAccent)
        .sheet(item: $sheet) { IntroSheetView(sheet: $0, copy: copy) }
        .environment(\.openURL, OpenURLAction { url in
            guard url.scheme == IntroSheet.linkScheme else { return .systemAction }
            sheet = .learnMore
            return .handled
        })
        .macWindowSize(width: 640, height: 760)
        .task {
            photos.load()
            #if DEBUG
            // Screenshots: `-introSheet learnMore|compare|everything|questions|tile3` opens that sheet.
            if let debug = IntroSheet(debugName: UserDefaults.standard.string(forKey: "introSheet")) {
                try? await Task.sleep(for: .seconds(1))
                sheet = debug
            }
            #endif
        }
        .task(id: photoStatus) {
            guard hasAccess else { return }
            stats.load()
            recent.load(limit: 3, checkLibrary: false, skipScreenshots: true)
        }
    }

    // MARK: - Chrome

    private var topBar: some View {
        HStack {
            // On the Mac, Back sits next to Continue; the window's buttons are up here.
            if current != .hook, !Device.isMac {
                Button { go(-1) } label: {
                    Image(systemName: "chevron.left").font(.body.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
                .accessibilityLabel("Back")
            }
            Spacer()
        }
        .frame(height: 44)
        .padding(.horizontal, 12)
        .padding(.top, Device.isMac ? 28 : 0)
    }

    @ViewBuilder private var background: some View {
        ZStack(alignment: .top) {
            Color.screenBackground
            if current == .hook, !typeSize.isAccessibilitySize {
                GeometryReader { geo in
                    PhotoWall(images: photos.images, motion: played.contains(.hook) ? .still : motion)
                        .frame(height: geo.size.height * 0.6)
                }
                .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.3), value: current == .hook)
    }

    private var footer: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, _ in
                    Capsule()
                        .fill(index == page ? Color.brandAccent : Color.secondary.opacity(0.32))
                        .frame(width: index == page ? 20 : 6, height: 6)
                }
            }
            .motion(Motion.tap, value: current)
            .accessibilityElement()
            .accessibilityLabel("Page \(page + 1) of \(Self.steps.count)")
            .padding(.bottom, DS.Spacing.md)

            HStack(spacing: 12) {
                if Device.isMac, current != .hook {
                    IntroButton(title: "Back", style: .secondary) { go(-1) }
                        .frame(maxWidth: 140)
                }
                // App Review 5.1.1(iv): the Photos pre-prompt has this one button and no way to skip it.
                IntroButton(title: buttonTitle, style: .primary, action: primary)
                    .keyboardShortcut(.defaultAction)
            }

            if current == .hook, !typeSize.isAccessibilitySize {
                // Telegram API terms 2.2: shown in the intro while Telegram is offered, readable, not tertiary.
                Text(footnote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 12)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, Device.isMac ? 24 : 8)
    }

    private var footnote: AttributedString {
        var text = AttributedString(copy.hookFootnote + " ")
        // No-break space: "Learn more" never splits across lines.
        var link = AttributedString(copy.learnMore.replacingOccurrences(of: " ", with: "\u{00A0}"))
        link.link = IntroSheet.learnMoreURL
        link.foregroundColor = Color.brandAccent
        link.font = .caption.weight(.semibold)
        text.append(link)
        return text
    }

    /// ← and → move between pages on the Mac (and an iPad keyboard); Return is the primary button.
    private var arrowKeys: some View {
        ZStack {
            Button("") { go(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("") { if current != .memories { go(1) } }.keyboardShortcut(.rightArrow, modifiers: [])
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    // MARK: - Navigation

    /// A system paging scroll view: the page follows the finger, and a swipe that starts on a tile or row never
    /// counts as a tap on it (a drag gesture over buttons did). Mac trackpads page it the same way.
    private var pager: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, step in
                    pageView(step)
                        .environment(\.introPageActive, index == page)
                        .containerRelativeFrame(.horizontal)
                        .id(index)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $scrolled)
        .scrollIndicators(.never)
        .onAppear { scrolled = page }
        .onChange(of: scrolled) { _, new in
            guard let new, new != page else { return }
            played.insert(current)
            page = new
        }
        .onChange(of: page) { _, new in
            guard scrolled != new else { return }
            // No bounce: a spring that overshoots the page leaves the paging scroll view off its page, and the next
            // swipe only settles it back instead of turning the page (UI test `testSwipeOnRowsTurnsPage`).
            withAnimation(motion == .still ? nil : .smooth(duration: 0.4)) { scrolled = new }
        }
    }

    private func go(_ delta: Int) {
        let next = page + delta
        guard Self.steps.indices.contains(next) else { return }
        played.insert(current)
        page = next
    }

    private var buttonTitle: String {
        switch current {
        case .hook: copy.hookButton
        case .memories: photoStatus == .notDetermined ? copy.continueButton : copy.finishButton
        default: copy.continueButton
        }
    }

    private func primary() {
        switch current {
        case .hook:
            Haptics.land()
            go(1)
        case .memories:
            guard photoStatus == .notDetermined else { finish(); return }
            // Whatever the answer, the person stays here: their numbers, or the no-access state. Both lead on to
            // the app (store-policy finding F7).
            Task {
                let status = await PhotoLibraryService.requestAuthorization()
                if status == .authorized || status == .limited { Haptics.land() }
                photoStatus = status
            }
        default:
            go(1)
        }
    }

    // MARK: - Pages

    @ViewBuilder private func pageView(_ step: IntroStep) -> some View {
        let motion = played.contains(step) ? .still : self.motion
        switch step {
        case .hook:
            HookPage(copy: copy, motion: motion, footnote: typeSize.isAccessibilitySize ? footnote : nil)
        case .compare:
            ComparePage(copy: copy, motion: motion) { sheet = .compare }
        case .features:
            FeaturesPage(copy: copy, motion: motion) { sheet = $0 }
        case .privacy:
            PrivacyPage(copy: copy, motion: motion, photo: photos.images.first) { sheet = .questions }
        case .memories:
            MemoriesPage(copy: copy, motion: motion, status: photoStatus, stats: stats, recent: recent,
                         demo: Array(photos.images.prefix(3)))
        }
    }
}

// MARK: - Motion

/// How much a page moves: in full, shortened (Low Power Mode), or not at all (Reduce Motion: the final frame).
enum IntroMotion: Equatable {
    case full, reduced, still

    init(reduceMotion: Bool) {
        if reduceMotion { self = .still } else if ProcessInfo.processInfo.isLowPowerModeEnabled { self = .reduced } else { self = .full }
    }

    /// Waits for the page slide to settle, so a page's own motion doesn't start in the same frames as the slide
    /// (the first slide hitched when both began together).
    static func afterPageChange(_ motion: IntroMotion) async {
        guard motion != .still else { return }
        try? await Task.sleep(for: .milliseconds(motion == .full ? 380 : 120))
    }

    /// A spring of `duration` in full, 200 ms when reduced, nothing when still.
    func spring(_ duration: Double, delay: Double = 0) -> Animation? {
        switch self {
        case .full: .spring(duration: duration, bounce: 0.25).delay(delay)
        case .reduced: .easeOut(duration: 0.2).delay(delay / 2)
        case .still: nil
        }
    }
}

/// True for the page on screen. The pager builds neighbours early; their motion waits until they're shown.
private struct IntroPageActiveKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var introPageActive: Bool {
        get { self[IntroPageActiveKey.self] }
        set { self[IntroPageActiveKey.self] = newValue }
    }
}

// MARK: - Shared pieces

/// Title, then one or two lines of body, both left-aligned (spec, "Layout and hierarchy").
private struct PageHeader: View {
    let title: String
    let text: String
    var large = false
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 34
    @ScaledMetric(relativeTo: .largeTitle) private var largeTitleSize: CGFloat = 40

    init(_ title: String, _ body: String, large: Bool = false) {
        self.title = title
        self.text = body
        self.large = large
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: large ? largeTitleSize : titleSize, weight: .bold))
                .tracking(-0.4)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(text)
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A page that scrolls when text is large or the screen is small; never cut off.
private struct PageScroll<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) { content }
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// An accent text link with a chevron ("See the full comparison ›").
private struct IntroLink: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(title)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.brandAccent)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .linkPointer()
        .accessibilityLabel(title)
    }
}

/// Full-width capsule: accent with white text, or a quiet grey one (Back on the Mac).
struct IntroButton: View {
    enum Style { case primary, secondary }
    let title: String
    var style: Style = .primary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.headline)
                .foregroundStyle(style == .primary ? Color.white : Color.primary)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(style == .primary ? DS.ColorToken.brandFill : Color.cardBackground, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(IntroPressStyle())
    }
}

private struct IntroPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(Motion.tap, value: configuration.isPressed)
    }
}

/// A Settings-style group: solid card, rows separated by hairlines.
private struct GroupCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct RowDivider: View {
    var body: some View { Divider().padding(.leading, 16) }
}

// MARK: - 1. One app for every photo

private struct HookPage: View {
    let copy: OnboardingCopy
    let motion: IntroMotion
    /// The Telegram notice, here instead of under the button at accessibility text sizes.
    let footnote: AttributedString?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Sits at the bottom, over the photo wall; scrolls instead of cutting off at the largest text sizes.
        GeometryReader { geo in
            ScrollView {
                text.frame(minHeight: geo.size.height, alignment: .bottomLeading)
            }
            .scrollBounceBehavior(.basedOnSize)
            // Large text starts at the title; otherwise the text rests at the bottom, under the photos.
            .defaultScrollAnchor(typeSize.isAccessibilitySize ? .top : .bottom)
        }
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            PageHeader(copy.hookTitle, copy.hookBody, large: true)
            Label {
                Text(copy.hookTrust)
            } icon: {
                Image(systemName: "lock.fill").foregroundStyle(Color.brandAccent)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.top, 12)
            if let footnote {
                Text(footnote).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 16)
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    }
}

/// Three tilted columns of sample photos that drift apart for nine seconds, then stop. Each column is flattened into
/// one layer, so the drift moves three bitmaps, not dozens of views; no badges, shadows or blur over it.
private struct PhotoWall: View {
    let images: [CGImage]
    let motion: IntroMotion
    @State private var drifted = false
    @State private var shown = false

    private static let ratios: [CGFloat] = [1.3, 1.0, 1.45, 1.1, 1.25, 0.95]
    private let spacing: CGFloat = 10

    var body: some View {
        GeometryReader { geo in
            let wall = geo.size.width * 1.35
            let width = (wall - spacing * 2) / 3
            HStack(alignment: .top, spacing: spacing) {
                ForEach(0..<3, id: \.self) { col in
                    column(col, width: width)
                        .drawingGroup()
                        // Neighbouring columns drift in opposite directions, which reads as depth.
                        .offset(y: (col == 1 ? -60 : 40) + (drifted ? (col == 1 ? 70 : -70) : 0))
                }
            }
            .frame(width: wall, alignment: .leading)
            .rotationEffect(.degrees(-8))
            .offset(x: -(wall - geo.size.width) / 2, y: -geo.size.height * 0.1)
        }
        .clipped()
        .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.55),
                                     .init(color: .clear, location: 1)],
                             startPoint: .top, endPoint: .bottom))
        .opacity(shown ? 1 : 0)
        .accessibilityHidden(true)
        // Starts once the photos are decoded, so each column is drawn once. Showing placeholders first redrew every
        // column when the photos arrived, and the iPhone trace showed hitches there.
        .onChange(of: images.isEmpty, initial: true) { _, empty in
            guard !empty, !shown else { return }
            switch motion {
            case .full:
                withAnimation(.easeOut(duration: 0.4)) { shown = true }
                withAnimation(.easeInOut(duration: 9)) { drifted = true }
            case .reduced:
                withAnimation(.easeOut(duration: 0.3)) { shown = true }
            case .still:
                shown = true
            }
        }
    }

    private func column(_ col: Int, width: CGFloat) -> some View {
        VStack(spacing: spacing) {
            ForEach(0..<6, id: \.self) { i in
                let n = i + col * 6
                IntroTile(image: images.isEmpty ? nil : images[n % images.count], index: n)
                    .frame(width: width, height: width * Self.ratios[(i + col * 2) % 6])
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
    }
}

/// A sample photo, or a soft gradient until it's decoded (or where none is bundled).
private struct IntroTile: View {
    let image: CGImage?
    let index: Int
    private static let palettes: [[Color]] = [[.orange, .pink], [.teal, .blue], [.green, .teal], [.purple, .indigo],
                                              [.yellow, .orange], [.pink, .red], [.cyan, .blue], [.mint, .green], [.blue, .purple]]

    var body: some View {
        if let image {
            Image(decorative: image, scale: 1).resizable().scaledToFill()
        } else {
            LinearGradient(colors: Self.palettes[index % Self.palettes.count], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

// MARK: - 2. How Lelvo compares

private struct ComparePage: View {
    let copy: OnboardingCopy
    let motion: IntroMotion
    let showFull: () -> Void
    @State private var checked = false
    @Environment(\.introPageActive) private var active
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        PageScroll {
            PageHeader(copy.compareTitle, copy.compareBody)
            GroupCard {
                if !typeSize.isAccessibilitySize {
                    HStack(spacing: 8) {
                        Spacer()
                        Text(copy.lelvoColumn).frame(width: CompareColumns.lelvo)
                        Text(copy.othersColumn).frame(width: CompareColumns.others, alignment: .leading)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 6)
                .accessibilityHidden(true)
                }
                ForEach(Array(copy.summaryRows.enumerated()), id: \.offset) { i, row in
                    if i > 0 || !typeSize.isAccessibilitySize { RowDivider() }
                    CompareRowLayout(copy: copy, othersText: Text(row.others)) {
                        Text(row.title).font(.subheadline)
                    } mark: {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.body)
                            .foregroundStyle(Color.brandAccent)
                            .scaleEffect(checked ? 1 : 0.4)
                            .opacity(checked ? 1 : 0)
                            .animation(motion.spring(0.35, delay: Double(i) * 0.09), value: checked)
                    } others: {
                        Text(row.others).font(.footnote).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(row.title). \(copy.lelvoColumn): yes. \(copy.othersColumn): \(row.others).")
                }
            }
            .padding(.top, 20)
            IntroLink(title: copy.compareLink, action: showFull)
                .padding(.top, 12)
        }
        .task(id: active) {
            guard active, !checked else { return }
            await IntroMotion.afterPageChange(motion)
            checked = true
        }
    }
}

enum CompareColumns {
    static let lelvo: CGFloat = 44
    static let others: CGFloat = 84
}

/// A comparison row: three columns, or stacked lines at accessibility text sizes where columns would break words.
private struct CompareRowLayout<Title: View, Mark: View, Others: View>: View {
    let copy: OnboardingCopy
    /// The "Most clouds" value as one line of text, for the stacked layout.
    let othersText: Text
    @ViewBuilder let title: Title
    @ViewBuilder let mark: Mark
    @ViewBuilder let others: Others
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                title
                HStack(spacing: 6) { mark; Text(copy.lelvoColumn).font(.footnote) }
                (Text("\(copy.othersColumn): ") + othersText)
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(spacing: 8) {
                title.frame(maxWidth: .infinity, alignment: .leading)
                mark.frame(width: CompareColumns.lelvo)
                others.frame(width: CompareColumns.others, alignment: .leading)
            }
        }
    }
}

// MARK: - 3. Everything in one app

private struct FeaturesPage: View {
    let copy: OnboardingCopy
    let motion: IntroMotion
    let open: (IntroSheet) -> Void
    @State private var risen = false
    @Environment(\.introPageActive) private var active
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        PageScroll {
            PageHeader(copy.featuresTitle, copy.featuresBody)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10),
                                     count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 10) {
                ForEach(Array(copy.tiles.enumerated()), id: \.offset) { i, tile in
                    Button { open(.tile(i)) } label: { FeatureTile(tile: tile) }
                        .buttonStyle(IntroPressStyle())
                        .platformHover(cornerRadius: 14)
                        .offset(y: risen ? 0 : 16)
                        .opacity(risen ? 1 : 0)
                        .animation(motion.spring(0.45, delay: Double(i) * 0.06), value: risen)
                        .accessibilityLabel("\(tile.title). \(tile.subtitle)")
                        .accessibilityHint("Shows more about it")
                }
            }
            .padding(.top, 20)
            IntroLink(title: copy.featuresLink) { open(.everything) }
                .padding(.top, 12)
        }
        .task(id: active) {
            guard active, !risen else { return }
            await IntroMotion.afterPageChange(motion)
            risen = true
        }
    }
}

private struct FeatureTile: View {
    let tile: OnboardingCopy.Tile

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                IconTile(icon: tile.icon, size: 34)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            Text(tile.title).font(.headline).foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
            Text(tile.subtitle).font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .multilineTextAlignment(.leading)
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 132, alignment: .topLeading)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// A white symbol on a coloured rounded square, like the icons in Settings. Colours follow `docs/DESIGN.md`: the brand
/// accent for backup and privacy, other system colours for the rest, never blue or indigo (a second accent).
private struct IconTile: View {
    let icon: OnboardingIcon
    var size: CGFloat = 30

    var body: some View {
        Image(systemName: icon.rawValue)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Self.color(icon), in: RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
            .accessibilityHidden(true)
    }

    static func color(_ icon: OnboardingIcon) -> Color {
        switch icon {
        case .backup, .autoBackup, .lock: Color.brandAccent
        case .space, .secondCopy, .trash, .key, .devices: .gray
        case .duplicates, .openSource: .teal
        case .restore, .importLibrary, .albums: .orange
        case .play: .pink
        case .search: .purple
        case .memories: .yellow
        case .map: .green
        }
    }
}

// MARK: - 4. End-to-end encrypted. Always.

private struct PrivacyPage: View {
    let copy: OnboardingCopy
    let motion: IntroMotion
    let photo: CGImage?
    let showQuestions: () -> Void

    var body: some View {
        PageScroll {
            SealArt(copy: copy, motion: motion, photo: photo)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            PageHeader(copy.privacyTitle, copy.privacyBody)
                .padding(.top, 8)
            GroupCard {
                ForEach(Array(copy.storageRows.enumerated()), id: \.offset) { i, row in
                    if i > 0 { RowDivider() }
                    HStack(spacing: 12) {
                        Image(systemName: "lock.fill").font(.subheadline).foregroundStyle(Color.brandAccent)
                            .accessibilityHidden(true)
                        Text(row.title).font(.subheadline)
                        Spacer(minLength: 8)
                        if let badge = row.badge {
                            if badge.caseInsensitiveCompare("Plus") == .orderedSame {
                                PlusBadge()
                            } else {
                                Text(badge).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.top, 20)
            IntroLink(title: copy.questionsLink, action: showQuestions)
                .padding(.top, 12)
        }
    }
}

/// A photo card; a round lock snaps onto it, then the photo turns into the sealed file the storage sees. Once.
private struct SealArt: View {
    let copy: OnboardingCopy
    let motion: IntroMotion
    let photo: CGImage?
    @State private var locked = false
    @State private var sealed = false
    @Environment(\.introPageActive) private var active

    var body: some View {
        ZStack(alignment: .topTrailing) {
            ZStack {
                IntroTile(image: photo, index: 3)
                    .frame(width: 150, height: 180)
                    .clipped()
                    .opacity(sealed ? 0 : 1)
                VStack(alignment: .leading, spacing: 6) {
                    Image(systemName: "doc.fill").font(.title2).foregroundStyle(.secondary)
                    Text(copy.sealFileName).font(.footnote.weight(.semibold).monospaced())
                    Text("CG1E:mvOrfa5vpbolKpiUJQy4f5UvnWUk7KLmQnt2")
                        .font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(2)
                    Spacer(minLength: 0)
                    Text(copy.sealCaption).font(.caption.weight(.semibold))
                }
                .padding(14)
                .frame(width: 150, height: 180, alignment: .topLeading)
                .background(Color.cardBackground)
                .opacity(sealed ? 1 : 0)
            }
            .frame(width: 150, height: 180)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.primary.opacity(0.08)))

            Image(systemName: "lock.fill")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 48, height: 48)
                .background(Color.brandAccent, in: Circle())
                .offset(x: 16, y: -16)
                .scaleEffect(locked ? 1 : 1.6)
                .opacity(locked ? 1 : 0)
        }
        .padding(.top, 16)
        .padding(.trailing, 16)
        .accessibilityElement()
        .accessibilityLabel("A photo locked into a file only you can open")
        .task(id: active) {
            guard active, !locked else { return }
            guard motion != .still else { locked = true; sealed = true; return }
            await IntroMotion.afterPageChange(motion)
            withAnimation(motion.spring(0.45)) { locked = true }
            Haptics.land()
            try? await Task.sleep(for: .milliseconds(motion == .full ? 450 : 150))
            withAnimation(motion == .full ? .easeInOut(duration: 0.5) : .easeOut(duration: 0.2)) { sealed = true }
        }
    }
}

// MARK: - 5. Memories

private struct MemoriesPage: View {
    let copy: OnboardingCopy
    let motion: IntroMotion
    let status: PHAuthorizationStatus
    @ObservedObject var stats: LibraryStats
    @ObservedObject var recent: RecentPhotos
    let demo: [CGImage]

    var body: some View {
        PageScroll {
            switch status {
            case .notDetermined: ask
            case .authorized, .limited: memories
            default: denied
            }
        }
    }

    /// Why access is needed and that nothing leaves the device yet. The system prompt follows "Continue".
    private var ask: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 40, weight: .medium))
                .foregroundStyle(Color.brandAccent)
                .symbolRenderingMode(.hierarchical)
                .padding(.top, 28)
                .padding(.bottom, 18)
                .accessibilityHidden(true)
            PageHeader(copy.permissionTitle, copy.permissionBody)
            if let note = copy.permissionNote {
                Label(note, systemImage: "info.circle")
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 16)
            }
        }
    }

    private var memories: some View {
        VStack(alignment: .leading, spacing: 0) {
            MemoriesCover(images: recent.photos.compactMap(\.image), demo: demo,
                          years: stats.yearRange.map { OnboardingCopy.yearRange(first: $0.first, last: $0.last) },
                          caption: OnboardingCopy.yearsCaption(stats.yearSpan), motion: motion)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)

            VStack(alignment: .leading, spacing: 2) {
                CountUp(value: stats.items, animate: motion != .still, size: 62)
                Text(copy.memoriesHeadline).font(.title3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 16)
            .accessibilityElement(children: .combine)

            if status == .limited {
                VStack(alignment: .leading, spacing: 4) {
                    Text(copy.limitedNote).font(.footnote).foregroundStyle(.secondary)
                    Button(copy.limitedButton) { PlatformActions.openPhotoSettings() }
                        .font(.footnote.weight(.semibold))
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.brandAccent)
                        .linkPointer()
                }
                .padding(.top, 8)
            }

            HStack(spacing: 10) {
                stat(stats.photos, copy.photosLabel)
                stat(stats.videos, copy.videosLabel)
                stat(stats.yearRange == nil ? 0 : stats.yearSpan, copy.yearsLabel)
            }
            .padding(.top, 20)

            SpaceBar(copy: copy, used: stats.used, freeable: stats.freeable, motion: motion)
                .padding(.top, 20)
        }
    }

    private func stat(_ value: Int, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            CountUp(value: value, animate: motion != .still, size: 22)
            Text(label).font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var denied: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: "photo.badge.exclamationmark")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.orange)
                .frame(width: 64, height: 64)
                .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(.top, 24)
                .padding(.bottom, 20)
                .accessibilityHidden(true)
            PageHeader(copy.deniedTitle, copy.deniedBody)
            Button(copy.openSettings) { PlatformActions.openPhotoSettings() }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.plain)
                .foregroundStyle(Color.brandAccent)
                .linkPointer()
                .padding(.top, 12)
        }
    }
}

/// A number that counts up once in about ten steps, with the system's digit transition.
private struct CountUp: View {
    let value: Int
    let animate: Bool
    let size: CGFloat
    @State private var shown = 0
    @ScaledMetric private var scale: CGFloat = 1

    var body: some View {
        Text(shown, format: .number)
            .font(.system(size: size * scale, weight: .bold))
            .monospacedDigit()
            .contentTransition(.numericText(value: Double(shown)))
            .accessibilityLabel(value.formatted())
            .task(id: value) {
                guard animate, value > 0, shown == 0 else { shown = value; return }
                for step in 1...10 {
                    try? await Task.sleep(for: .milliseconds(55))
                    withAnimation(.snappy(duration: 0.2)) { shown = value * step / 10 }
                }
            }
    }
}

/// Three of the person's own photos dealt like a Memories cover: two tilted behind, one in front with their years,
/// slowly zooming out once. Sample photos stand in until theirs arrive; never a spinner.
private struct MemoriesCover: View {
    let images: [PlatformImage]
    let demo: [CGImage]
    let years: String?
    let caption: String
    let motion: IntroMotion
    @State private var dealt = false
    @State private var zoomed = false
    @Environment(\.introPageActive) private var active

    var body: some View {
        ZStack {
            card(2).rotationEffect(.degrees(dealt ? -9 : 0)).offset(x: dealt ? -62 : 0, y: 10)
            card(1).rotationEffect(.degrees(dealt ? 8 : 0)).offset(x: dealt ? 62 : 0, y: 10)
            picture(0)
                .scaleEffect(zoomed ? 1 : 1.15)
                .frame(width: 156, height: 208)
                .clipped()
                // White on a dark gradient in both themes: it sits on a photo.
                .overlay { LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .center, endPoint: .bottom) }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 2) {
                        if let years { Text(years).font(.caption.weight(.semibold)).opacity(0.9) }
                        Text(caption).font(.headline).fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(.white)
                    .padding(12)
                }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.primary.opacity(0.1)))
        }
        .frame(height: 230)
        .accessibilityElement()
        .accessibilityLabel([years, caption].compactMap { $0 }.joined(separator: ", "))
        .task(id: active) {
            guard active, !dealt else { return }
            switch motion {
            case .full:
                withAnimation(.spring(duration: 0.6, bounce: 0.2).delay(0.15)) { dealt = true }
                withAnimation(.easeOut(duration: 7)) { zoomed = true }
            case .reduced:
                withAnimation(.easeOut(duration: 0.2)) { dealt = true }
                zoomed = true
            case .still:
                dealt = true
                zoomed = true
            }
        }
    }

    private func card(_ i: Int) -> some View {
        picture(i)
            .frame(width: 132, height: 176)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.primary.opacity(0.1)))
            .opacity(dealt ? 1 : 0)
    }

    @ViewBuilder private func picture(_ i: Int) -> some View {
        if i < images.count {
            Image(platformImage: images[i]).resizable().scaledToFill()
        } else {
            IntroTile(image: demo.isEmpty ? nil : demo[i % demo.count], index: i + 5)
        }
    }
}

/// "86 GB on this iPhone" and "about 38 GB to free", with a bar filled to that share once.
private struct SpaceBar: View {
    let copy: OnboardingCopy
    let used: Int64?
    let freeable: Int64?
    let motion: IntroMotion
    @State private var filled = false

    private var share: CGFloat {
        guard let used, let freeable, used > 0 else { return 0 }
        return min(1, CGFloat(Double(freeable) / Double(used)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(used.map { "\(Self.size($0)) \(copy.onDevice)" } ?? " ")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                Text(freeable.map { "about \(Self.size($0)) \(copy.toFree)" } ?? " ")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.brandAccent)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.cardBackground)
                    Capsule().fill(Color.brandAccent)
                        .frame(width: geo.size.width * (filled ? share : 0))
                }
            }
            .frame(height: 8)
            Text(copy.spaceNote).font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .onChange(of: share, initial: true) { _, new in
            guard new > 0, !filled else { return }
            withAnimation(motion == .still ? nil : (motion == .full ? .easeOut(duration: 0.65) : .easeOut(duration: 0.2))) { filled = true }
        }
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

// MARK: - Sheets

enum IntroSheet: Identifiable, Hashable {
    case learnMore, compare, everything, questions
    case tile(Int)

    var id: Self { self }

    #if DEBUG
    init?(debugName: String?) {
        switch debugName {
        case "learnMore": self = .learnMore
        case "compare": self = .compare
        case "everything": self = .everything
        case "questions": self = .questions
        case let name? where name.hasPrefix("tile"): self = .tile(min(7, max(0, Int(name.dropFirst(4)) ?? 0)))
        default: return nil
        }
    }
    #endif

    static let linkScheme = "lelvo-intro"
    static let learnMoreURL = URL(string: "\(linkScheme):learn-more")
}

private struct IntroSheetView: View {
    let sheet: IntroSheet
    let copy: OnboardingCopy
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            content
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                            .keyboardShortcut(.cancelAction)
                    }
                }
        }
        .tint(Color.brandAccent)
        .largeSheet()
    }

    @ViewBuilder private var content: some View {
        switch sheet {
        case .learnMore: LearnMoreSheet(copy: copy)
        case .compare: CompareSheet(copy: copy)
        case .everything: EverythingSheet(copy: copy)
        case .questions: QuestionsSheet(copy: copy)
        case .tile(let i): TileSheet(copy: copy, tile: copy.tiles[i])
        }
    }
}

/// Icon and title, centred, at the top of a sheet.
private struct SheetHero: View {
    let icon: String
    let title: String
    var text: String?
    var tint: Color = .brandAccent

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 60, height: 60)
                .background(tint.opacity(0.14), in: Circle())
                .accessibilityHidden(true)
            Text(title).font(.title2.weight(.bold)).multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            if let text {
                Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .listRowBackground(Color.clear)
    }
}

private struct LearnMoreSheet: View {
    let copy: OnboardingCopy

    var body: some View {
        Form {
            Section { SheetHero(icon: "checkmark.shield.fill", title: copy.independenceTitle, text: copy.independenceBody) }
            Section(copy.independenceSection) {
                ForEach(copy.providers, id: \.name) { provider in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(provider.name).font(.subheadline.weight(.semibold))
                        Text(provider.detail).font(.footnote).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 2)
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .platformGroupedForm()
        .navigationTitle("").inlineNavigationTitle()
    }
}

private struct CompareSheet: View {
    let copy: OnboardingCopy
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Form {
            ForEach(copy.compareGroups, id: \.title) { group in
                Section {
                    ForEach(group.rows, id: \.title) { row in
                        CompareRowLayout(copy: copy, othersText: othersText(row.others)) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.title).font(.subheadline)
                                if let detail = row.detail {
                                    Text(detail).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        } mark: {
                            if row.lelvo {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.brandAccent)
                            } else {
                                Text("No").font(.footnote).foregroundStyle(.secondary)
                            }
                        } others: {
                            switch row.others {
                            case .check: Image(systemName: "checkmark").foregroundStyle(.secondary)
                            case .text(let t): Text(t).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(label(row))
                    }
                } header: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(group.title).frame(maxWidth: .infinity, alignment: .leading)
                        if !typeSize.isAccessibilitySize {
                            Group {
                                Text(copy.lelvoColumn).frame(width: CompareColumns.lelvo)
                                Text(copy.othersColumn).frame(width: CompareColumns.others, alignment: .leading)
                        }
                        .font(.caption)
                        .lineLimit(1)
                        }
                    }
                }
            }
        }
        .platformGroupedForm()
        .navigationTitle(copy.fullCompareTitle).inlineNavigationTitle()
    }

    private func othersText(_ others: OnboardingCopy.Others) -> Text {
        switch others {
        case .check: Text(Image(systemName: "checkmark"))
        case .text(let t): Text(t)
        }
    }

    private func label(_ row: OnboardingCopy.CompareRow) -> String {
        let others: String
        switch row.others {
        case .check: others = "yes"
        case .text(let t): others = t
        }
        return [row.title, row.detail].compactMap { $0 }.joined(separator: ", ")
            + ". \(copy.lelvoColumn): \(row.lelvo ? "yes" : "no"). \(copy.othersColumn): \(others)."
    }
}

private struct EverythingSheet: View {
    let copy: OnboardingCopy

    var body: some View {
        Form {
            ForEach(copy.everything, id: \.title) { group in
                Section(group.title) {
                    ForEach(group.rows, id: \.title) { feature in
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(feature.title).font(.subheadline)
                                Text(feature.detail).font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        } icon: {
                            IconTile(icon: feature.icon, size: 28)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            if let footnote = copy.everythingFootnote {
                Section { } footer: { Text(footnote) }
            }
        }
        .platformGroupedForm()
        .navigationTitle(copy.everythingTitle).inlineNavigationTitle()
    }
}

private struct TileSheet: View {
    let copy: OnboardingCopy
    let tile: OnboardingCopy.Tile

    var body: some View {
        Form {
            Section { SheetHero(icon: tile.icon.rawValue, title: tile.title, tint: IconTile.color(tile.icon)) }
            Section {
                Text(tile.detail).font(.body).fixedSize(horizontal: false, vertical: true)
                NavigationLink(copy.featuresLink) { EverythingSheet(copy: copy) }
                    .foregroundStyle(Color.brandAccent)
            }
        }
        .platformGroupedForm()
        .navigationTitle("").inlineNavigationTitle()
    }
}

private struct QuestionsSheet: View {
    let copy: OnboardingCopy

    var body: some View {
        Form {
            Section { Text(copy.questionsSubtitle).font(.subheadline).foregroundStyle(.secondary) }
            Section {
                ForEach(copy.questions, id: \.question) { q in
                    DisclosureGroup {
                        Text(q.answer).font(.subheadline).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, 4)
                    } label: {
                        Text(q.question).font(.subheadline.weight(.semibold))
                    }
                }
            }
        }
        .platformGroupedForm()
        .navigationTitle(copy.questionsTitle).inlineNavigationTitle()
    }
}

// MARK: - 7. First win

/// The last onboarding step once Photos access is granted.
/// New library: the user picks the photo that matters to them and watches it land in Telegram, for real.
/// Restored library: welcome back, with how much came back and which photos here are already safe.
/// Uploads go through the normal backup (one queued item), so pacing and FLOOD_WAIT handling are the engine's own.
struct FirstBackupView: View {
    /// Items found in the library that was just restored; nil or 0 for a new or empty library.
    var restored: Int?
    /// True when older pages of the library are still restoring in the background.
    var restoringMore = false
    let done: () -> Void

    enum Phase: Equatable { case choosing, uploading, safe, alreadySafe, nothing, stuck(String) }

    @ObservedObject private var activity = BackupActivity.shared
    @StateObject private var recent = RecentPhotos()
    @State private var phase: Phase = .choosing
    @State private var selected: String?
    @State private var progress: Double = 0
    @State private var shownCount = 0
    /// On by default: this is the moment they've just seen a photo arrive. Saved when they tap "Start using Lelvo".
    @State private var autoBackup = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var returning: Bool { (restored ?? 0) > 0 }
    private var finished: Bool { phase == .safe || phase == .alreadySafe }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if returning { welcomeBack }
                    else if phase == .choosing { chooser }
                    else { upload }
                }
                .padding(.horizontal, 24)
                .padding(.top, 24)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            buttons
        }
        .task { recent.load(limit: returning ? 9 : 12) }
        .onChange(of: recent.loaded) { _, loaded in if loaded, recent.photos.isEmpty, !returning { phase = .nothing } }
        .onChange(of: activity.lanes) { _, lanes in
            guard phase == .uploading, let lane = lanes.values.first, lane.total > 0 else { return }
            withAnimation(.easeOut(duration: 0.4)) { progress = min(0.97, Double(lane.sent) / Double(lane.total)) }
        }
    }

    // MARK: Restored library

    private var welcomeBack: some View {
        VStack(alignment: .leading, spacing: 18) {
            Image(systemName: "checkmark.icloud.fill").font(.system(size: 34, weight: .semibold)).foregroundStyle(.green)
                .frame(width: 64, height: 64)
                .background(Color.green.opacity(0.15), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .symbolEffect(.bounce, value: shownCount > 0)
            Text("Welcome back").font(.system(size: 34, weight: .bold))
            VStack(alignment: .leading, spacing: 2) {
                Text(restoringMore ? "\(shownCount.formatted())+" : shownCount.formatted())
                    .font(.system(size: 52, weight: .heavy, design: .rounded)).monospacedDigit()
                    .foregroundStyle(Color.accentColor)
                    .contentTransition(.numericText(value: Double(shownCount)))
                Text(restoringMore
                     ? "photos and videos found so far — the rest will finish restoring in the background while you browse."
                     : "photos and videos are in \(StorageWords.current.yourLibrary)")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            photoGrid(selectable: false)
            Label("A green cloud means that photo on this \(Device.name) is already in your library.\(autoBackup ? "" : " Back up now sends the rest.")",
                  systemImage: "info.circle")
                .font(.footnote).foregroundStyle(.primary.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
        }
        .task { await countUp(to: restored ?? 0) }
    }

    /// 0 → total in about a second and a half, easing out, then a success tap. Driven step by step rather than by one
    /// implicit animation, which the screen's own entrance transition swallowed.
    private func countUp(to total: Int) async {
        guard total > 0 else { return }
        if reduceMotion { shownCount = total; return }
        try? await Task.sleep(for: .milliseconds(350))
        let steps = 36
        for i in 1...steps {
            let k = Double(i) / Double(steps), eased = 1 - pow(1 - k, 3)
            withAnimation(.snappy(duration: 0.08)) { shownCount = Int((Double(total) * eased).rounded()) }
            try? await Task.sleep(for: .milliseconds(40))
            if Task.isCancelled { return }
        }
        Haptics.success()
    }

    // MARK: New library

    private var chooser: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Choose your first photo").font(.system(size: 32, weight: .bold))
            Text("Pick one that matters to you. You'll watch it arrive in your library.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            photoGrid(selectable: true).padding(.top, 4)
        }
    }

    /// The photos for the end-of-setup moment: the recent ones, without the one that was just backed up.
    private var readyImages: [PlatformImage] {
        recent.photos.filter { $0.id != selected }.compactMap(\.image)
    }

    @ViewBuilder private var upload: some View {
        if finished, readyImages.count >= 4 {
            LibraryReadyView(images: readyImages, detail: detail)
                .padding(.top, 10)
                .transition(.opacity)
        } else {
            uploadProgress
        }
    }

    private var uploadProgress: some View {
        VStack(spacing: 22) {
            ring.padding(.top, 30)
            VStack(spacing: 10) {
                Text(title).font(.system(size: 30, weight: .bold)).multilineTextAlignment(.center)
                Text(detail).foregroundStyle(.primary.opacity(0.75)).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .animation(.default, value: phase)
        }
        .frame(maxWidth: .infinity)
    }

    private func photoGrid(selectable: Bool) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
            ForEach(recent.photos) { photo in
                let isSelected = selected == photo.id
                Button {
                    guard selectable else { return }
                    Haptics.selection()
                    withAnimation(.spring(duration: 0.25)) { selected = isSelected ? nil : photo.id }
                } label: {
                    Color.primary.opacity(0.08).aspectRatio(1, contentMode: .fit)
                        .overlay { if let image = photo.image { Image(platformImage: image).resizable().scaledToFill() } }
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(alignment: .topTrailing) {
                            if photo.backedUp {
                                Circle().fill(Color.green).frame(width: 20, height: 20)
                                    .overlay { Image(systemName: "icloud.fill").font(.system(size: 10)).foregroundStyle(.white) }
                                    .padding(5)
                            }
                        }
                        .overlay(alignment: .bottomTrailing) {
                            if isSelected {
                                Image(systemName: "checkmark.circle.fill").font(.title2).symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, Color.accentColor).padding(6)
                                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                            }
                        }
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(isSelected ? Color.accentColor : .clear, lineWidth: 3))
                        .scaleEffect(isSelected ? 0.94 : 1)
                }
                .buttonStyle(.plain)
                .disabled(!selectable)
                .accessibilityLabel(photo.backedUp ? "Photo, already backed up" : "Photo")
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            }
        }
    }

    // MARK: Buttons

    @ViewBuilder private var buttons: some View {
        VStack(spacing: 10) {
            if returning || finished || phase == .nothing {
                // Also with no photos yet: the switch is saved below, so it's always shown before it is.
                autoBackupCard
                PrimaryCapsuleButton(title: "Start using Lelvo") {
                    Prefs.defaults.set(autoBackup, forKey: Prefs.Key.autoBackup)
                    done()
                }
                Text("You can change this in Settings.").font(.footnote).foregroundStyle(.primary.opacity(0.6))
            } else if phase == .choosing {
                PrimaryCapsuleButton(title: "Back up this photo", enabled: selected != nil) {
                    if let selected { Task { await upload(selected) } }
                }
                Button("Skip for now", action: done).font(.subheadline.weight(.semibold)).foregroundStyle(.primary.opacity(0.7))
            } else {
                PrimaryCapsuleButton(title: "Continue in the background", action: done)
            }
        }
        .padding(.horizontal, 24).padding(.vertical, 12)
    }

    private var autoBackupCard: some View {
        Toggle(isOn: $autoBackup) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Back up new photos automatically").font(.headline).foregroundStyle(.primary)
                Text("When you open Lelvo, in the background, and overnight.")
                    .font(.footnote).foregroundStyle(.primary.opacity(0.7))
            }
        }
        .tint(.accentColor)
        .padding(14)
        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    // MARK: Upload

    private var title: String {
        switch phase {
        case .choosing, .uploading: return "Backing up your first photo"
        case .safe: return "Your first photo is safe."
        case .alreadySafe: return "That photo is already safe."
        case .nothing: return "You're ready."
        case .stuck: return "Your first backup is waiting"
        }
    }

    private var detail: String {
        switch phase {
        case .choosing, .uploading: return "Uploading the original to your library."
        case .safe: return "Backed up and checked, at full quality.\(autoBackup ? "" : " Back up now sends the rest.")"
        case .alreadySafe: return "It's in your library.\(autoBackup ? "" : " Back up now sends the rest.")"
        case .nothing: return "There are no photos on this \(Device.name) yet. New ones can be backed up any time."
        case .stuck(let reason): return "\(reason) It carries on by itself once that's sorted."
        }
    }

    private var ring: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.1), lineWidth: 6)
            Circle().trim(from: 0, to: finished ? 1 : progress)
                .stroke(finished ? Color.green : Color.accentColor, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Group {
                if let image = recent.photos.first(where: { $0.id == selected })?.image {
                    Image(platformImage: image).resizable().scaledToFill()
                } else {
                    Color.primary.opacity(0.08).overlay { Image(systemName: "photo").font(.largeTitle).foregroundStyle(.secondary) }
                }
            }
            .frame(width: 150, height: 150)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            Image(systemName: "checkmark").font(.system(size: 22, weight: .bold)).foregroundStyle(.white)
                .frame(width: 50, height: 50).background(Color.green, in: Circle())
                .overlay(Circle().stroke(Color.screenBackground, lineWidth: 3))
                .offset(x: 72, y: 72)
                .scaleEffect(finished ? 1 : 0.6)
                .opacity(finished ? 1 : 0)
                .animation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.45), value: finished)
        }
        .frame(width: 200, height: 200)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
    }

    private func upload(_ id: String) async {
        let env = AppEnvironment.shared
        withAnimation(.spring(duration: 0.45)) { phase = .uploading }
        if recent.photos.first(where: { $0.id == id })?.backedUp == true {
            phase = .alreadySafe
            Haptics.success()
            return
        }
        _ = await Task.detached { env.engine.enqueue(localIdentifiers: [id]) }.value
        appLog("Onboarding: backing up the chosen first photo")
        activity.message = nil
        ContinuedBackup.start(everything: false)
        // Poll the index: "safe" means the engine saw Telegram confirm every part at the right size.
        var sawRunning = false
        for second in 0..<600 {
            try? await Task.sleep(for: .seconds(1))
            if Task.isCancelled { return }
            let item = await Task.detached { try? env.store.item(localIdentifier: id) }.value
            switch item?.status {
            case .backedUp?:
                withAnimation(.easeOut(duration: 0.3)) { progress = 1 }
                phase = .safe
                Haptics.success()
                appLog("Onboarding: first photo backed up")
                return
            case .failed?:
                phase = .stuck(item?.lastError ?? "The upload didn't go through. It's listed under Backup › Failed.")
                return
            default:
                if activity.isRunning { sawRunning = true; if phase != .uploading { phase = .uploading } }
                // The run ended, or never started, with the photo still queued: a setting such as Wi-Fi only is
                // holding it back.
                else if !activity.isStarting && (sawRunning || second > 1), let message = activity.message { phase = .stuck(message) }
            }
        }
    }
}


// MARK: - Data

/// Down-sampled sample photos bundled for the App Review demo (iOS only); the Mac falls back to gradients.
@MainActor
final class IntroPhotos: ObservableObject {
    @Published private(set) var images: [CGImage] = []

    func load() {
        // The iPhone has them in its demo library; the Mac, which has no demo library, in a folder of its own.
        guard images.isEmpty,
              let folder = DemoMode.folder ?? Bundle.main.url(forResource: "IntroPhotos", withExtension: nil) else { return }
        Task.detached(priority: .userInitiated) {
            let loaded: [CGImage] = (1...24).compactMap { n in
                let url = folder.appendingPathComponent(String(format: "photo%02d.jpg", n))
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                kCGImageSourceCreateThumbnailWithTransform: true,
                                                kCGImageSourceThumbnailMaxPixelSize: 240]
                return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            }
            await MainActor.run { self.images = loaded }
        }
    }
}

/// The newest photos on this device, with whether each is already in the library. Fetched off the main actor;
/// thumbnails are published together so they can be dealt out in one go.
@MainActor
final class RecentPhotos: ObservableObject {
    struct Photo: Identifiable {
        let id: String
        var image: PlatformImage?
        let backedUp: Bool
    }

    @Published private(set) var photos: [Photo] = []
    @Published private(set) var loaded = false
    private var started = false

    /// `checkLibrary`: false before sign-in, when there's no library yet; only the device's photos are read.
    /// `skipScreenshots`: for pictures that should look like someone's photos, not their screens.
    func load(limit: Int, checkLibrary: Bool = true, skipScreenshots: Bool = false) {
        guard !started else { return }
        started = true
        let env = AppEnvironment.shared
        Task {
            let found: [(PHAsset, Bool)] = await Task.detached(priority: .userInitiated) {
                let options = PHFetchOptions()
                options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
                options.fetchLimit = limit
                if skipScreenshots {
                    options.predicate = NSPredicate(format: "(mediaSubtypes & %d) == 0", PHAssetMediaSubtype.photoScreenshot.rawValue)
                }
                let assets = PHAsset.fetchAssets(with: .image, options: options)
                return (0..<assets.count).map { i in
                    let asset = assets.object(at: i)
                    return (asset, checkLibrary && (try? env.store.item(localIdentifier: asset.localIdentifier))?.status == .backedUp)
                }
            }.value
            var photos = found.map { Photo(id: $0.0.localIdentifier, image: nil, backedUp: $0.1) }
            for (i, (asset, _)) in found.enumerated() { photos[i].image = await Self.thumbnail(asset) }
            self.photos = photos
            loaded = true
        }
    }

    private static func thumbnail(_ asset: PHAsset) async -> PlatformImage? {
        await withCheckedContinuation { done in
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = true
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 360, height: 360), contentMode: .aspectFill,
                                                  options: options) { image, _ in done.resume(returning: image) }
        }
    }
}

/// The person's own library for the last intro page: counts first (instant), then the year range (two one-item
/// fetches), then space: what the device holds and how much of the library is stored on it, which Free Up Space could
/// give back once it's backed up. All read on the device, off the main actor; nothing is uploaded.
@MainActor
final class LibraryStats: ObservableObject {
    @Published private(set) var items = 0
    @Published private(set) var photos = 0
    @Published private(set) var videos = 0
    @Published private(set) var yearRange: (first: Int, last: Int)?
    /// Space in use on this device, all apps.
    @Published private(set) var used: Int64?
    /// Originals stored on this device, so "about" what freeing up space could return.
    @Published private(set) var freeable: Int64?
    private var started = false
    nonisolated private static let locallyAvailable = NSSelectorFromString("locallyAvailable")

    /// Years between the oldest and newest item, at least one.
    var yearSpan: Int { yearRange.map { max(1, $0.last - $0.first) } ?? 1 }

    func load() {
        guard !started else { return }
        started = true
        Task.detached(priority: .userInitiated) {
            let photos = PHAsset.fetchAssets(with: .image, options: nil).count
            let videos = PHAsset.fetchAssets(with: .video, options: nil).count
            let calendar = Calendar.current
            func edge(ascending: Bool) -> Int? {
                let options = PHFetchOptions()
                options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: ascending)]
                options.fetchLimit = 1
                return PHAsset.fetchAssets(with: options).firstObject?.creationDate.map { calendar.component(.year, from: $0) }
            }
            let range = edge(ascending: true).flatMap { first in edge(ascending: false).map { (first: first, last: $0) } }
            let volume = try? URL(fileURLWithPath: NSHomeDirectory())
                .resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
            let used: Int64? = volume.flatMap { v in
                guard let total = v.volumeTotalCapacity, let free = v.volumeAvailableCapacityForImportantUsage else { return nil }
                return max(0, Int64(total) - free)
            }
            await MainActor.run {
                self.photos = photos
                self.videos = videos
                self.items = photos + videos
                self.yearRange = range
                self.used = used
            }
            let assets = PHAsset.fetchAssets(with: nil)
            var local: Int64 = 0
            for i in 0..<assets.count {
                // The originals Lelvo backs up (photo or video, and a Live Photo's video) that are on this device.
                for r in PHAssetResource.assetResources(for: assets.object(at: i))
                where [.photo, .video, .pairedVideo].contains(r.type) {
                    // `fileSize` and `locallyAvailable` aren't public API, but PHAssetResource has answered to them
                    // since iOS 10 and macOS 10.15. Checked first: KVC on a missing key would end the app.
                    if r.responds(to: Self.locallyAvailable), (r.value(forKey: "locallyAvailable") as? Bool) != true { continue }
                    local += (r.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0
                }
            }
            let measured = min(local, used ?? local)
            await MainActor.run { self.freeable = measured }
            appLog("Intro: library has \(photos + videos) items, \(measured >> 20) MB on the device")
        }
    }
}
