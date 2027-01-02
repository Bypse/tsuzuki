import LibraryKit
import SourceKit
import SwiftUI

struct ReaderScreen: View {
    @Environment(AppModel.self) private var app
    let request: ReaderRequest
    @Environment(\.dismiss) private var dismiss
    @State private var model: ReaderModel?
    @State private var drag = CloseDrag()

    var body: some View {
        GeometryReader { geometry in
            let insets = geometry.safeAreaInsets
            let size = CGSize(width: geometry.size.width + insets.leading + insets.trailing, height: geometry.size.height + insets.top + insets.bottom)
            ZStack {
                if let model { ReaderContent(model: model) { closing($0, in: size) } } else { Color.black.ignoresSafeArea() }
            }
            .modifier(CloseMotion(drag: drag, size: size))
        }
        .presentationBackground(.clear)
        .task {
            guard model == nil else { return }
            let model = ReaderModel(request: request, app: app)
            self.model = model
            await model.start()
        }
    }
}

extension ReaderScreen {
    /// Follows the finger, then either leaves or springs back.
    private func closing(_ event: CloseGesture.Event, in size: CGSize) {
        guard !drag.isClosing else { return }
        switch event {
        case .moved(let offset): drag.offset = offset
        case .cancelled: withAnimation(.snappy(duration: 0.25)) { drag.offset = .zero }
        case .released(let offset, let velocity):
            let isDown = offset.height > offset.width
            let (distance, speed, length) = isDown ? (offset.height, velocity.height, size.height) : (offset.width, velocity.width, size.width)
            guard CloseGesture.closes(distance: distance, velocity: speed, length: length) else {
                withAnimation(.snappy(duration: 0.25)) { drag.offset = .zero }
                return
            }
            drag.isClosing = true
            app.haptic()
            withAnimation(.easeOut(duration: 0.2)) {
                drag.offset = isDown ? CGSize(width: 0, height: size.height) : CGSize(width: size.width, height: 0)
            } completion: {
                // It has already left the screen, so the usual closing animation would only add a delay.
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { dismiss() }
            }
        }
    }
}

private struct ReaderContent: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    let model: ReaderModel
    let onClose: (CloseGesture.Event) -> Void

    @State private var showsControls = true
    @State private var showsSettings = false
    @State private var showsChapters = false
    @State private var sliderPage: Double?
    @State private var isSliding = false
    /// True for a while after a jump, so the way back is there even without the controls.
    @State private var hasJustJumped = false

    private var app: AppModel { model.app }
    private var controlsVisible: Bool { showsControls || voiceOver || model.problem != nil }

    var body: some View {
        @Bindable var model = model
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                Color(uiColor: app.preferences.readerBackground.color).ignoresSafeArea()
                pages.ignoresSafeArea()
                filters
                if let problem = model.problem {
                    ProblemView(error: problem) { Task { await model.start() } }
                        .environment(\.colorScheme, app.preferences.readerBackground == .white ? .light : .dark)
                } else if model.segments.isEmpty { ProgressView().controlSize(.large).tint(.gray) }
                if !controlsVisible, app.preferences.showsPageNumber, model.pageCount > 0 { pageNumber }
                if !controlsVisible, model.isBookmarked(model.currentPage, in: model.currentChapterID) { ribbon }
            }
            .onChange(of: size, initial: true) {
                model.maxWidth = Int(min(2600, max(size.width, size.height * 0.75) * scale * 1.3))
                model.usesSpreads = model.settings.twoPagesInLandscape && size.width > size.height * 1.1
            }
            .onChange(of: model.settings.twoPagesInLandscape) { _, on in model.usesSpreads = on && size.width > size.height * 1.1 }
        }
        .overlay(alignment: .top) { if controlsVisible { topBar.transition(.move(edge: .top).combined(with: .opacity)) } }
        .overlay(alignment: .bottom) {
            VStack(spacing: 10) {
                if let point = model.returnPoint, controlsVisible || hasJustJumped { backButton(point).transition(.opacity) }
                if controlsVisible, model.problem == nil { bottomBar.transition(.move(edge: .bottom).combined(with: .opacity)) }
            }
            .padding(.bottom, controlsVisible ? 0 : 34)
            .animation(.snappy(duration: 0.25), value: model.returnPoint)
        }
        .task(id: model.returnPoint) {
            guard model.returnPoint != nil else { return }
            hasJustJumped = true
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { withAnimation { hasJustJumped = false } }
        }
        .ignoresSafeArea(.keyboard)
        // The slider only has a position of its own while it's held. On iPad it can otherwise keep an old one.
        .onChange(of: [model.currentChapterID, "\(model.currentPage)"]) { (sliderPage, isSliding) = (nil, false) }
        .sheet(item: $model.chosenPage) { PageSheet(model: model, chosen: $0) }
        .statusBarHidden(!controlsVisible)
        .persistentSystemOverlays(controlsVisible ? .automatic : .hidden)
        .tint(app.preferences.accent.color)
        .sheet(isPresented: $showsSettings) { ReaderSettingsSheet(model: model) }
        .sheet(isPresented: $showsChapters) { chapterList }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = app.preferences.keepsScreenOn }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            model.endSession()
        }
        .onChange(of: phase) { _, phase in
            if phase == .background { model.endSession() } else if phase == .active { model.resumeSession() }
        }
    }

    @ViewBuilder
    private var pages: some View {
        if !model.segments.isEmpty {
            switch model.direction {
            case .webtoon: WebtoonReader(model: model, onTap: tapped, onSwipe: hideControls, onClose: onClose)
            default: PagedReader(model: model, onTap: tapped, onSwipe: hideControls, onClose: onClose).id(model.direction)
            }
        }
    }

    private var filters: some View {
        ZStack {
            Color.orange.opacity(app.preferences.warmth * 0.35).blendMode(.multiply)
            Color.black.opacity(app.preferences.dimming)
        }
        .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
    }

    private func tapped(_ action: TapAction) {
        if model.isAutoScrolling {
            model.isAutoScrolling = false
            withAnimation(.snappy(duration: 0.25)) { showsControls = true }
            return
        }
        withAnimation(.snappy(duration: 0.25)) { showsControls = action == .menu ? !showsControls : false }
    }

    private func hideControls() {
        guard showsControls else { return }
        withAnimation(.snappy(duration: 0.25)) { showsControls = false }
    }

    private var pageNumber: some View {
        Text("\(model.currentPage + 1) / \(model.pageCount)").font(.caption2.weight(.semibold)).monospacedDigit().foregroundStyle(.white)
            .padding(.horizontal, 9).padding(.vertical, 4).background(.black.opacity(0.5), in: .capsule)
            .padding(.horizontal, 12).padding(.bottom, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: app.preferences.pageNumberPosition.alignment)
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    // MARK: Bars

    private var topBar: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                circle("Close", "xmark") { dismiss() }
                Button { showsChapters = true } label: {
                    VStack(spacing: 1) {
                        Text(model.manga.title).font(.subheadline.weight(.semibold))
                        Text(model.chapter(model.currentChapterID)?.name ?? " ").font(.caption).foregroundStyle(.secondary)
                    }
                    .lineLimit(1).padding(.horizontal, 16).frame(maxWidth: .infinity, minHeight: 46).contentShape(.capsule)
                }
                .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .capsule)
                .accessibilityHint("Shows all chapters")
                bookmarkMenu
                circle("Reader Settings", "textformat.size") { showsSettings = true }
            }
        }
        .padding(.horizontal, 14).padding(.top, 6).frame(maxWidth: 760)
    }

    private var bookmarkMenu: some View {
        let (chapterID, page) = (model.currentChapterID, model.currentPage)
        let hasPage = model.isBookmarked(page, in: chapterID), hasChapter = model.chapter(chapterID)?.isBookmarked == true
        return Menu {
            Button(hasPage ? "Remove Page Bookmark" : "Bookmark This Page", systemImage: hasPage ? "bookmark.slash" : "bookmark") { model.toggleBookmark(page, in: chapterID) }
            Button(hasChapter ? "Remove Chapter Bookmark" : "Bookmark Chapter", systemImage: hasChapter ? "book.closed.fill" : "book.closed") { model.toggleBookmark() }
            Divider()
            Button("Save or Share Page", systemImage: "square.and.arrow.up") { model.chosenPage = .init(chapterID: chapterID, page: page) }
        } label: {
            Image(systemName: hasPage || hasChapter ? "bookmark.fill" : "bookmark").font(.body.weight(.semibold)).frame(width: 46, height: 46).contentShape(.circle)
        }
        .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .circle)
        .disabled(model.pageCount == 0).accessibilityLabel("Bookmark or Share")
    }

    private var ribbon: some View {
        Image(systemName: "bookmark.fill").font(.title3).foregroundStyle(.tint).shadow(radius: 2).padding(.trailing, 18).padding(.top, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).allowsHitTesting(false).accessibilityHidden(true)
    }

    private func backButton(_ point: ReaderModel.ReturnPoint) -> some View {
        let chapter = point.chapterID == model.currentChapterID ? nil : model.chapter(point.chapterID)?.name
        return Button("Back to \(chapter.map { "\($0), " } ?? "")Page \(point.page + 1)", systemImage: "arrow.uturn.backward") { Task { await model.jumpBack() } }
            .font(.subheadline.weight(.semibold)).lineLimit(1).padding(.horizontal, 18).frame(height: 44).contentShape(.capsule)
            .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .capsule)
    }

    private func circle(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: symbol, action: action).labelStyle(.iconOnly).font(.body.weight(.semibold))
            .frame(width: 46, height: 46).contentShape(.circle).buttonStyle(.plain).glassEffect(.regular.interactive(), in: .circle)
    }

    private var bottomBar: some View {
        let isReversed = model.direction == .rightToLeft
        let last = Double(max(1, model.pageCount - 1))
        let page = Int(sliderPage ?? Double(model.currentPage))
        return VStack(spacing: 10) {
            if model.direction == .webtoon {
                Button("Scroll by Itself", systemImage: "play.fill") {
                    model.isAutoScrolling = true
                    hideControls()
                }
                .font(.subheadline.weight(.semibold)).padding(.horizontal, 18).frame(height: 44).contentShape(.capsule)
                .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .capsule)
            }
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    chapterButton(forward: false)
                    HStack(spacing: 12) {
                        Text("\(page + 1)").frame(minWidth: 24)
                        Slider(value: Binding(get: { sliderPage ?? Double(model.currentPage) }, set: { if isSliding { sliderPage = $0.rounded() } }), in: 0...last) {
                            Text("Page")
                        } onEditingChanged: { editing in
                            // A last value can arrive after letting go. Keeping it would show the wrong page from then on.
                            isSliding = editing
                            if editing { model.isAutoScrolling = false }
                            guard !editing else { return }
                            if let value = sliderPage { model.slide(to: Int(value)) }
                            sliderPage = nil
                        }
                        .accessibilityValue("Page \(page + 1) of \(model.pageCount)")
                        .accessibilityAdjustableAction { model.jump(to: model.currentPage + ($0 == .increment ? 1 : -1)) }
                        Text("\(model.pageCount)").frame(minWidth: 24)
                    }
                    .font(.footnote.weight(.semibold)).monospacedDigit()
                    .padding(.horizontal, 14).frame(height: 50).glassEffect(.regular, in: .capsule)
                    // The numbers must read normally even though the track runs the other way.
                    chapterButton(forward: true)
                }
                .environment(\.layoutDirection, isReversed ? .rightToLeft : .leftToRight)
            }
        }
        .disabled(model.pageCount == 0)
        .padding(.horizontal, 14).padding(.bottom, 6).frame(maxWidth: 760)
    }

    private func chapterButton(forward: Bool) -> some View {
        let chapter = model.neighbor(of: model.currentChapterID, forward: forward)
        return circle(forward ? "Next Chapter" : "Previous Chapter", forward ? "forward.end.fill" : "backward.end.fill") {
            if let chapter { Task { await model.skip(to: chapter) } }
        }
        .disabled(chapter == nil).opacity(chapter == nil ? 0.4 : 1)
    }

    private var chapterList: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List(model.chapters.filter { $0.externalURL == nil }) { chapter in
                    Button {
                        showsChapters = false
                        if chapter.id != model.currentChapterID { Task { await model.skip(to: chapter) } }
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(chapter.name).fontWeight(chapter.id == model.currentChapterID ? .bold : .regular)
                                if let caption = chapter.subtitle ?? chapter.scanGroup { Text(caption).font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            if chapter.id == model.currentChapterID { Image(systemName: "book.fill").foregroundStyle(.tint) }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain).id(chapter.id)
                }
                .onAppear { proxy.scrollTo(model.currentChapterID, anchor: .center) }
            }
            .navigationTitle("Chapters").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { showsChapters = false } } }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct ReaderSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: ReaderModel

    var body: some View {
        @Bindable var app = model.app
        NavigationStack {
            Form {
                Section {
                    ReaderSettingsFields(settings: $model.settings, suggested: model.manga.suggestedDirection)
                    Toggle("Only for this manga", isOn: Binding(get: { model.hasOwnSettings }, set: { model.setOwnSettings($0) }))
                } footer: {
                    Text(model.hasOwnSettings ? "These choices apply to \(model.manga.title) only." : model.manga.suggestedDirection == .webtoon ? "These choices apply to all webtoons without their own settings."
                        : "These choices apply to all manga without their own settings.")
                }
                Section("Screen") { ReaderScreenFields(preferences: $app.preferences) }
            }
            .navigationTitle("Reader").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
    }
}

extension ReadingDirection {
    var name: String {
        switch self {
        case .rightToLeft: "Right to left"
        case .leftToRight: "Left to right"
        case .vertical: "Vertical pages"
        case .webtoon: "Webtoon"
        }
    }

    var symbol: String {
        switch self {
        case .rightToLeft: "arrow.left.square"
        case .leftToRight: "arrow.right.square"
        case .vertical: "arrow.down.square"
        case .webtoon: "scroll"
        }
    }
}

struct ReaderSettingsFields: View {
    @Binding var settings: ReaderSettings
    var suggested: ReadingDirection?

    var body: some View {
        Picker("Reading direction", selection: $settings.direction) {
            Text(suggested.map { "Automatic (\($0.name.lowercased()))" } ?? "Automatic").tag(ReadingDirection?.none)
            ForEach([ReadingDirection.rightToLeft, .leftToRight, .vertical, .webtoon], id: \.self) {
                Label($0.name, systemImage: $0.symbol).tag(Optional($0))
            }
        }
        if (settings.direction ?? suggested) == .webtoon {
            LabeledContent("Side margins") { Slider(value: $settings.webtoonMargin, in: 0...0.3, step: 0.05) { Text("Side margins") } }
        } else {
            Toggle("Two pages in landscape", isOn: $settings.twoPagesInLandscape)
            if settings.twoPagesInLandscape { Toggle("Shift page pairs", isOn: $settings.offsetSpreads) }
            Toggle("Crop borders", isOn: $settings.cropBorders)
        }
        Picker("Page color", selection: $settings.tone) { ForEach(PageTone.allCases, id: \.self) { Text($0.name).tag($0) } }
    }
}

struct ReaderScreenFields: View {
    @Binding var preferences: Preferences

    var body: some View {
        LabeledContent("Dimming") { Slider(value: $preferences.dimming, in: 0...0.75) { Text("Dimming") } }
        LabeledContent("Warmth") { Slider(value: $preferences.warmth, in: 0...1) { Text("Warmth") } }
        Picker("Background", selection: $preferences.readerBackground) {
            ForEach(ReaderBackground.allCases, id: \.self) { Text($0.name).tag($0) }
        }
        Picker("Tap zones", selection: $preferences.tapZones) { ForEach(TapZones.allCases, id: \.self) { Text($0.name).tag($0) } }
        if preferences.tapZones != .off { Toggle("Swap tap zones", isOn: $preferences.swapTapZones) }
        Toggle("Animate page turns", isOn: $preferences.animatesTurns)
        Toggle("Swipe to close", isOn: $preferences.swipeToClose)
        Toggle("Show page number", isOn: $preferences.showsPageNumber)
        if preferences.showsPageNumber {
            Picker("Page number position", selection: $preferences.pageNumberPosition) { ForEach(PagePosition.allCases, id: \.self) { Text($0.name).tag($0) } }
        }
        LabeledContent("Hands-free speed") { Slider(value: $preferences.autoScrollSpeed, in: 30...400) { Text("Hands-free speed") } }
        Toggle("Keep screen on", isOn: $preferences.keepsScreenOn)
    }
}
