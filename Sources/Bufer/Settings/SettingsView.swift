import AppKit
import BuferCore
import SwiftUI

private struct SettingsSectionOffsetKey: PreferenceKey {
    static let defaultValue: [SettingsView.Section: CGFloat] = [:]

    static func reduce(
        value: inout [SettingsView.Section: CGFloat],
        nextValue: () -> [SettingsView.Section: CGFloat]
    ) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct SettingsView: View {
    enum Section: String, CaseIterable, Identifiable {
        case general
        case shortcut
        case storage
        case excluded
        case updates

        var id: String { rawValue }

        var symbolName: String {
            switch self {
            case .general: return "gearshape"
            case .shortcut: return "command"
            case .storage: return "internaldrive"
            case .excluded: return "nosign"
            case .updates: return "arrow.down.circle"
            }
        }
    }

    private static let sidebarWidth: CGFloat = 214
    /// Fixed so always-visible scroll bars cannot push cards off the grid.
    private static let detailContentWidth = ClipboardPanelController.panelSize.width
        - sidebarWidth - 1 - AppSpacing.gutter * 2

    let model: SettingsViewModel
    var onBack: () -> Void = {}
    var onAddExcludedApp: () -> Void = {}
    var onQuit: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedSection: Section = .general
    @State private var hoveredSection: Section?
    @State private var isBackHovering = false
    @State private var isConfirmingClearHistory = false
    @State private var scrollTargetRequestID = 0
    @State private var programmaticScrollTask: Task<Void, Never>?

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: Self.sidebarWidth)

            Rectangle()
                .fill(AppTheme.hairline)
                .frame(width: 1)

            detailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(
            width: ClipboardPanelController.panelSize.width,
            height: ClipboardPanelController.panelSize.height
        )
        .background(AppTheme.glassTint)
        .preferredColorScheme(model.appearance.preferredColorScheme)
        .onAppear {
            isConfirmingClearHistory = false
            selectedSection = .general
        }
        .onDisappear {
            isConfirmingClearHistory = false
            programmaticScrollTask?.cancel()
            programmaticScrollTask = nil
        }
        .onChange(of: model.unpinnedItemCount) { _, count in
            if count == 0 {
                isConfirmingClearHistory = false
            }
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button {
                    onBack()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(AppTheme.textSoft)

                        Text(text("settings.backToHistory", "History"))
                            .font(AppFont.row)
                            .foregroundStyle(AppTheme.text)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        Keycap(text: "Esc")
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: AppRadius.row, style: .continuous)
                            .fill(isBackHovering ? AppTheme.hoverTint : Color.clear)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: AppRadius.row, style: .continuous))
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .onHover { hovering in
                    isBackHovering = hovering
                }
                .help(text("settings.backToHistoryHint", "Return to clipboard history (Esc)"))
                .accessibilityIdentifier("settings.backToHistory")
                .accessibilityLabel(Text(text("settings.backToHistory", "History")))
            }
            .padding(.horizontal, 10)
            .frame(height: 54)
            .background(WindowDragArea())
            .overlay(alignment: .bottom) {
                Hairline()
            }

            VStack(alignment: .leading, spacing: 3) {
                ForEach(Section.allCases) { section in
                    sidebarRow(for: section)
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)

            WindowDragArea()
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            sidebarFooter
        }
    }

    private func sidebarRow(for section: Section) -> some View {
        let isSelected = selectedSection == section
        let isHovered = hoveredSection == section
        let attentionColor = attentionDotColor(for: section)

        return Button {
            selectedSection = section
            scrollTargetRequestID += 1
            programmaticScrollTask?.cancel()
            programmaticScrollTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                programmaticScrollTask = nil
            }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: section.symbolName)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isSelected ? AppTheme.accent : AppTheme.textSoft)
                    .frame(width: 16)

                Text(sidebarTitle(for: section))
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(AppTheme.text)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if let attentionColor {
                    Circle()
                        .fill(attentionColor)
                        .frame(width: 6, height: 6)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: AppRadius.row, style: .continuous)
                    .fill(
                        isSelected
                            ? AppTheme.accentSoft
                            : (isHovered ? AppTheme.hoverTint : Color.clear)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: AppRadius.row, style: .continuous))
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { hovering in
            hoveredSection = hovering ? section : (hoveredSection == section ? nil : hoveredSection)
        }
        .accessibilityIdentifier("settings.section.\(section.rawValue)")
        .accessibilityLabel(Text(sectionTitle(for: section)))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var sidebarFooter: some View {
        HStack(spacing: 8) {
            Text(AppMetadata.menuHeader)
                .font(AppFont.helper)
                .foregroundStyle(AppTheme.textFaint)
                .lineLimit(1)

            Spacer(minLength: 4)

            Button(text("menuBar.menu.quit", "Quit")) {
                onQuit()
            }
            .buttonStyle(QuietQuitButtonStyle())
            .accessibilityIdentifier("settings.quit")
        }
        .padding(.leading, 20)
        .padding(.trailing, 12)
        .frame(height: AppSpacing.footerHeight)
        .overlay(alignment: .top) {
            Hairline()
        }
    }

    // MARK: - Detail pane

    private var detailPane: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(text("settings.title", "Settings"))
                    .font(AppFont.title)
                    .foregroundStyle(AppTheme.text)

                Spacer(minLength: 8)

                Button {
                    model.refreshStatus()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(QuietIconButtonStyle())
                .help(text("settings.accessibility.refresh", "Refresh"))
                .accessibilityIdentifier("settings.refreshPermissions")
                .accessibilityLabel(Text(text("settings.accessibility.refresh", "Refresh")))
            }
            .padding(.leading, AppSpacing.gutter)
            .padding(.trailing, AppSpacing.gutter - 8)
            .frame(height: 54)
            .background(WindowDragArea())
            .overlay(alignment: .bottom) {
                Hairline()
            }

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: AppSpacing.section) {
                        if let message = model.configErrorMessage {
                            configErrorBanner(message)
                        }
                        if model.hasDegradedHistoryStorage {
                            historyStorageDegradedBanner
                        } else if let message = model.historyErrorMessage {
                            historyErrorBanner(message)
                        } else if model.hasHistoryWriteFailure {
                            historyWriteFailureBanner
                        }
                        if model.hasPreservedCorruptHistory {
                            historyCorruptBackupBanner
                        }
                        if model.pasteboardAccessNeedsAttention {
                            pasteboardAccessBanner
                        }

                        ForEach(Section.allCases) { section in
                            sectionContent(for: section)
                                .id(section)
                                .background(
                                    GeometryReader { geo in
                                        Color.clear.preference(
                                            key: SettingsSectionOffsetKey.self,
                                            value: [section: geo.frame(in: .named("settingsScroll")).minY]
                                        )
                                    }
                                )
                        }
                    }
                    .frame(width: Self.detailContentWidth, alignment: .leading)
                    .padding(.leading, AppSpacing.gutter)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 14)
                    .padding(.bottom, AppSpacing.gutter)
                }
                .coordinateSpace(name: "settingsScroll")
                .defaultScrollAnchor(.top)
                .onPreferenceChange(SettingsSectionOffsetKey.self) { offsets in
                    guard programmaticScrollTask == nil else {
                        return
                    }
                    let threshold: CGFloat = 48
                    let passed = Section.allCases.filter { section in
                        guard let minY = offsets[section] else { return false }
                        return minY <= threshold
                    }
                    let active = passed.last ?? Section.allCases.first ?? .general
                    if selectedSection != active {
                        selectedSection = active
                    }
                }
                .onChange(of: scrollTargetRequestID) { _, _ in
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                        proxy.scrollTo(selectedSection, anchor: .top)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func sectionContent(for section: Section) -> some View {
        switch section {
        case .general:
            appearanceSection
        case .shortcut:
            shortcutSection
        case .storage:
            historySection
        case .excluded:
            excludedSection
        case .updates:
            updatesSection
        }
    }

    /// Short names for the narrow sidebar; full names stay in the section headers.
    private func sidebarTitle(for section: Section) -> String {
        switch section {
        case .shortcut:
            return text("settings.shortcut.sidebar", "Shortcut")
        case .excluded:
            return text("settings.excluded.sidebar", "Exclusions")
        case .general, .storage, .updates:
            return sectionTitle(for: section)
        }
    }

    private func sectionTitle(for section: Section) -> String {
        switch section {
        case .general:
            return text("settings.general.section", "System")
        case .shortcut:
            return text("settings.shortcut.section", "Global Shortcut")
        case .storage:
            return text("settings.storage.section", "Storage")
        case .excluded:
            return text("settings.excluded.section", "Excluded Applications")
        case .updates:
            return text("settings.updates.section", "Updates")
        }
    }

    private func attentionDotColor(for section: Section) -> Color? {
        switch section {
        case .general:
            return model.configErrorMessage != nil ? AppTheme.danger : nil
        case .shortcut:
            if model.pasteboardAccessNeedsAttention {
                return AppTheme.warning
            }
            return model.isAccessibilityGranted ? nil : AppTheme.warning
        case .storage:
            return model.hasHistoryStorageIssue ? AppTheme.danger : nil
        case .excluded:
            return nil
        case .updates:
            if case .available = model.updates.state {
                return AppTheme.accent
            }
            return nil
        }
    }

    // MARK: - Banners

    private func configErrorBanner(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(message)
                .font(AppFont.helperStrong)
                .foregroundStyle(AppTheme.danger)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if model.hasUnreadableConfig {
                Button(text("settings.config.restoreDefaults", "Restore Defaults")) {
                    _ = model.restoreDefaultConfig()
                }
                .buttonStyle(AppButtonStyle(.secondary))
                .accessibilityIdentifier("settings.restoreDefaultConfig")
                .accessibilityLabel(Text(text(
                    "settings.config.restoreDefaults",
                    "Restore Defaults"
                )))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(AppTheme.dangerSoft, in: RoundedRectangle(cornerRadius: AppRadius.card))
    }

    private var historyStorageDegradedBanner: some View {
        historyStorageBanner(
            title: text("settings.storage.degradedTitle", "History storage unavailable"),
            detail: text(
                "settings.storage.degradedDetail",
                "Couldn't read or write the history file. Existing data was preserved and new changes aren't being saved."
            )
        )
        .accessibilityIdentifier("settings.historyStorageDegradedBanner")
    }

    private func historyErrorBanner(_ message: String) -> some View {
        historyStorageBanner(title: message)
            .accessibilityIdentifier("settings.historyErrorBanner")
    }

    private var historyWriteFailureBanner: some View {
        historyStorageBanner(title: text("status.storageError", "Couldn't update history on disk"))
            .accessibilityIdentifier("settings.historyWriteFailureBanner")
    }

    private var historyCorruptBackupBanner: some View {
        historyStorageBanner(
            title: text("settings.storage.corruptBackupTitle", "Clipboard history was damaged"),
            detail: text(
                "settings.storage.corruptBackupDetail",
                "The damaged file was backed up beside history.json and a new history was started. This notice disappears once the backup is removed."
            )
        )
        .accessibilityIdentifier("settings.historyCorruptBackupBanner")
    }

    private func historyStorageBanner(title: String, detail: String? = nil) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "externaldrive.badge.exclamationmark")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AppTheme.danger)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(AppFont.label)
                    .foregroundStyle(AppTheme.danger)
                    .fixedSize(horizontal: false, vertical: true)

                if let detail {
                    Text(detail)
                        .font(AppFont.helper)
                        .foregroundStyle(AppTheme.textSoft)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 4)
        }
        .settingsRowPadding()
        .background(AppTheme.dangerSoft, in: RoundedRectangle(cornerRadius: AppRadius.card))
    }

    private var pasteboardAccessBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AppTheme.warning)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(text("settings.pasteboard.title", "Pasteboard Access"))
                        .font(AppFont.label)
                        .foregroundStyle(AppTheme.warning)

                    Text(pasteboardAccessDetail)
                        .font(AppFont.helper)
                        .foregroundStyle(AppTheme.textSoft)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button(text("settings.pasteboard.openSettings", "Open Access Settings")) {
                    model.openPasteboardSettings()
                }
                .buttonStyle(AppLinkButtonStyle())
                .accessibilityIdentifier("settings.pasteboardSettings")
                .accessibilityLabel(Text(text(
                    "settings.pasteboard.openSettings",
                    "Open Access Settings"
                )))
            }

            Spacer(minLength: 4)
        }
        .settingsRowPadding()
        .background(AppTheme.warningSoft, in: RoundedRectangle(cornerRadius: AppRadius.card))
    }

    private var pasteboardAccessDetail: String {
        switch model.pasteboardAccessState {
        case .denied:
            return text(
                "settings.pasteboard.deniedDetail",
                "macOS is blocking pasteboard reads. Allow access in System Settings."
            )
        case .requiresApproval:
            return text(
                "settings.pasteboard.askDetail",
                "New copies are not saved while macOS is set to Ask. Choose Always Allow in System Settings."
            )
        case .allowed:
            return text("settings.pasteboard.allowedDetail", "Bufer can read new clipboard copies.")
        }
    }

    // MARK: - Tracking

    private var trackingRow: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(text("settings.tracking.saveHistory", "Save Clipboard History"))
                    .font(AppFont.row)
                    .foregroundStyle(AppTheme.text)

                Text(model.isTrackingPaused
                    ? text(
                        "settings.tracking.pauseDetail",
                        "New copies are not saved while tracking is paused."
                    )
                    : text(
                        "settings.tracking.activeDetail",
                        "New copies are saved to history automatically."
                    ))
                .font(AppFont.helper)
                .foregroundStyle(model.isTrackingPaused ? AppTheme.textSoft : AppTheme.textFaint)
                .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 6)

            settingsToggle(
                label: text("settings.tracking.saveHistory", "Save Clipboard History"),
                identifier: "settings.pauseTracking",
                isOn: Binding(
                    get: { !model.isTrackingPaused },
                    set: { model.setTrackingPaused(!$0) }
                )
            )
            .accessibilityValue(Text(model.isTrackingPaused
                ? text("settings.tracking.paused", "Tracking is paused")
                : text("settings.tracking.active", "Tracking is active")))
        }
        .settingsRowPadding()
    }

    // MARK: - Shortcut and Auto-Paste

    private var shortcutSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.labelToCard) {
            SectionLabel(sectionTitle(for: .shortcut))

            SettingsCard {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 8) {
                        Text(text("settings.shortcut.record", "Record Shortcut"))
                            .font(AppFont.row)
                            .foregroundStyle(AppTheme.text)
                            .padding(.top, 7)

                        Spacer(minLength: 8)

                        ShortcutRecorderView(
                            hotkey: model.hotkey,
                            registrationState: model.hotkeyState,
                            onShortcutRecorded: { model.updateHotkey($0) },
                            onReset: { model.resetHotkeyToDefault() },
                            onRecordingChanged: { model.setRecordingShortcut($0) }
                        )
                    }

                    if let message = model.hotkeyStatusMessage {
                        Text(message)
                            .font(AppFont.helper)
                            .foregroundStyle(model.hotkeyStatusIsError ? AppTheme.danger : AppTheme.textFaint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .settingsRowPadding()

                CardDivider()

                accessibilityRow
            }
        }
    }

    private var accessibilityRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(AppTheme.textSoft)
                    .frame(width: 16)

                Text(text("settings.accessibility.title", "Accessibility"))
                    .font(AppFont.row)
                    .foregroundStyle(AppTheme.text)

                Spacer(minLength: 6)

                HStack(spacing: 4) {
                    Circle()
                        .fill(model.isAccessibilityGranted ? AppTheme.accent : AppTheme.danger)
                        .frame(width: 5, height: 5)
                    Text(model.isAccessibilityGranted
                        ? text("settings.accessibility.granted", "Granted")
                        : text("settings.accessibility.denied", "Not granted"))
                        .font(AppFont.helperStrong)
                        .foregroundStyle(model.isAccessibilityGranted ? AppTheme.accent : AppTheme.danger)
                }
            }

            Text(model.isAccessibilityGranted
                ? text(
                    "settings.accessibility.grantedDetail",
                    "Bufer can paste the selected item into the active app."
                )
                : text(
                    "settings.accessibility.deniedDetail",
                    "Without access, Return copies the item and you paste it yourself."
                ))
                .font(AppFont.helper)
                .foregroundStyle(AppTheme.textFaint)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button(text("settings.accessibility.openSettings", "Open System Settings")) {
                    model.openAccessibilitySettings()
                }
                .buttonStyle(AppButtonStyle(.secondary))
                .accessibilityIdentifier("settings.accessibilitySettings")
                .accessibilityLabel(Text(text(
                    "settings.accessibility.openSettings",
                    "Open System Settings"
                )))

                Spacer(minLength: 0)
            }
        }
        .settingsRowPadding()
    }

    // MARK: - History and Storage

    private var historySection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.labelToCard) {
            SectionLabel(sectionTitle(for: .storage))

            SettingsCard {
                labeledPicker(
                    title: text("settings.storage.limitLabel", "History Limit"),
                    identifier: "settings.historyLimit",
                    selection: Binding(
                        get: { model.historyLimit },
                        set: { option in
                            Task { @MainActor in await model.setHistoryLimit(option) }
                        }
                    )
                ) {
                    ForEach(HistoryLimitOption.allCases, id: \.self) { option in
                        Text(String(
                            format: text("settings.storage.limit.option", "%d entries"),
                            Int32(option.rawValue)
                        ))
                        .tag(option)
                    }
                }

                CardDivider()

                labeledPicker(
                    title: text("settings.storage.retentionLabel", "Keep History For"),
                    identifier: "settings.retentionPeriod",
                    selection: Binding(
                        get: { model.retentionPeriod },
                        set: { option in
                            Task { @MainActor in await model.setRetentionPeriod(option) }
                        }
                    )
                ) {
                    ForEach(RetentionPeriodOption.allCases, id: \.self) { option in
                        Text(retentionOptionLabel(for: option))
                            .tag(option)
                    }
                }

                CardDivider()

                clearHistoryRow
            }
        }
    }

    private func labeledPicker<Value: Hashable, Content: View>(
        title: String,
        identifier: String,
        selection: Binding<Value>,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(AppFont.row)
                .foregroundStyle(AppTheme.text)

            Spacer(minLength: 8)

            Picker(title, selection: selection) {
                content()
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(maxWidth: 190, alignment: .trailing)
            .accessibilityIdentifier(identifier)
            .accessibilityLabel(Text(title))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private func retentionOptionLabel(for option: RetentionPeriodOption) -> String {
        switch option {
        case .sevenDays:
            return text("settings.storage.retention.sevenDays", "7 days")
        case .thirtyDays:
            return text("settings.storage.retention.thirtyDays", "30 days")
        case .ninetyDays:
            return text("settings.storage.retention.ninetyDays", "90 days")
        case .forever:
            return text("settings.storage.retention.forever", "Forever")
        }
    }

    @ViewBuilder
    private var clearHistoryRow: some View {
        if isConfirmingClearHistory && model.unpinnedItemCount > 0 {
            VStack(alignment: .leading, spacing: 6) {
                Text(text("confirm.clearHistory.title", "Clear history?"))
                    .font(AppFont.label)
                    .foregroundStyle(AppTheme.danger)

                Text(text(
                    "confirm.clearHistory.message",
                    "All unpinned entries and their attachments will be removed. Pinned entries will stay."
                ))
                .font(AppFont.helper)
                .foregroundStyle(AppTheme.textSoft)
                .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 6) {
                    Spacer(minLength: 0)

                    Button(text("confirm.cancel", "Cancel")) {
                        isConfirmingClearHistory = false
                    }
                    .buttonStyle(AppButtonStyle(.secondary))
                    .accessibilityIdentifier("settings.cancelClearHistory")
                    .accessibilityLabel(Text(text("confirm.cancel", "Cancel")))

                    Button(role: .destructive) {
                        isConfirmingClearHistory = false
                        Task { @MainActor in _ = await model.clearUnpinnedHistory() }
                    } label: {
                        Text(text("confirm.clearHistory.confirm", "Clear"))
                    }
                    .buttonStyle(AppButtonStyle(.destructive))
                    .accessibilityIdentifier("settings.confirmClearHistory")
                    .accessibilityLabel(Text(text("confirm.clearHistory.confirm", "Clear")))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
        } else {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(text("actions.clearHistory", "Clear History"))
                        .font(AppFont.row)
                        .foregroundStyle(AppTheme.text)

                    Text(text(
                        "settings.storage.footer",
                        "Pinned entries are never removed. Images are saved up to 25 MB."
                    ))
                    .font(AppFont.helper)
                    .foregroundStyle(AppTheme.textFaint)
                    .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                Button(text("menuBar.menu.clearHistory", "Clear History…")) {
                    isConfirmingClearHistory = true
                }
                .buttonStyle(AppButtonStyle(.secondary))
                .disabled(model.unpinnedItemCount == 0)
                .accessibilityIdentifier("settings.clearHistory")
                .accessibilityLabel(Text(text("menuBar.menu.clearHistory", "Clear History…")))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
        }
    }

    // MARK: - Excluded Applications

    private var excludedSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.labelToCard) {
            SectionLabel(sectionTitle(for: .excluded))

            SettingsCard {
                if model.excludedApps.isEmpty {
                    Text(text("settings.excluded.empty", "No excluded applications"))
                        .font(AppFont.helper)
                        .foregroundStyle(AppTheme.textFaint)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 9)
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(model.excludedApps.enumerated()), id: \.element.id) { index, app in
                                if index > 0 {
                                    CardDivider()
                                }
                                excludedAppRow(app)
                            }
                        }
                    }
                    .defaultScrollAnchor(.top)
                    .scrollIndicators(.automatic)
                    .frame(maxHeight: 168)
                }

                CardDivider()

                if let message = model.excludedAppErrorMessage {
                    Text(message)
                        .font(AppFont.helper)
                        .foregroundStyle(AppTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.top, 8)
                }

                HStack(spacing: 6) {
                    Button(text("settings.excluded.add", "Add…")) {
                        onAddExcludedApp()
                    }
                    .buttonStyle(AppButtonStyle(.secondary))
                    .accessibilityIdentifier("settings.addExcludedApp")
                    .accessibilityLabel(Text(text("settings.excluded.add", "Add…")))

                    Spacer(minLength: 6)

                    Button(text("settings.excluded.reset", "Reset List")) {
                        model.resetExcludedAppsToDefault()
                    }
                    .buttonStyle(AppButtonStyle(.secondary))
                    .disabled(model.excludedApps == BuferConfig.defaultExcludedApps)
                    .accessibilityIdentifier("settings.resetExcludedApps")
                    .accessibilityLabel(Text(text("settings.excluded.reset", "Reset List")))
                }
                .settingsRowPadding()
            }

            Text(text(
                "settings.excluded.footer",
                "Copies from these apps are not saved to history."
            ))
            .font(AppFont.helper)
            .foregroundStyle(AppTheme.textFaint)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 3)
        }
    }

    private func excludedAppRow(_ app: ExcludedApp) -> some View {
        HStack(spacing: 8) {
            excludedAppIcon(for: app)

            VStack(alignment: .leading, spacing: 1) {
                Text(app.displayName)
                    .font(AppFont.row)
                    .foregroundStyle(AppTheme.text)
                    .lineLimit(1)

                Text(app.bundleIdentifier)
                    .font(AppFont.helper)
                    .foregroundStyle(AppTheme.textFaint)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 6)

            Button {
                model.removeExcludedApp(bundleIdentifier: app.bundleIdentifier)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(QuietIconButtonStyle())
            .help(text("settings.excluded.remove", "Remove"))
            .accessibilityIdentifier("settings.removeExcludedApp.\(app.bundleIdentifier)")
            .accessibilityLabel(Text(String(
                format: text("settings.excluded.removeAccessibility", "Remove %@ from excluded apps"),
                app.displayName
            )))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private func excludedAppIcon(for app: ExcludedApp) -> some View {
        if let icon = model.appIcon(for: app.bundleIdentifier) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: 16, height: 16)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "app")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AppTheme.textFaint)
                .frame(width: 16, height: 16)
                .accessibilityHidden(true)
        }
    }

    // MARK: - Appearance and System

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.labelToCard) {
            SectionLabel(sectionTitle(for: .general))

            SettingsCard {
                trackingRow

                CardDivider()

                HStack(spacing: 10) {
                    SettingsRowText(title: text("settings.appearance.label", "Theme"))

                    Spacer(minLength: 6)

                    Picker(
                        text("settings.appearance.label", "Theme"),
                        selection: Binding(
                            get: { model.appearance },
                            set: { model.setAppearance($0) }
                        )
                    ) {
                        Text(text("settings.appearance.system", "System"))
                            .tag(AppearanceMode.system)
                        Text(text("settings.appearance.light", "Light"))
                            .tag(AppearanceMode.light)
                        Text(text("settings.appearance.dark", "Dark"))
                            .tag(AppearanceMode.dark)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                    // The selected segment draws white text, so it needs the button fill.
                    .tint(AppTheme.accentButtonFill)
                    .accessibilityIdentifier("settings.appearance")
                    .accessibilityLabel(Text(text("settings.appearance.label", "Theme")))
                }
                .settingsRowPadding()

                CardDivider()

                panelPositionRow

                CardDivider()

                linkPreviewsRow

                CardDivider()

                launchAtLoginRow
            }
        }
    }

    private var panelPositionRow: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(text("settings.general.panelPosition", "Panel Position"))
                    .font(AppFont.row)
                    .foregroundStyle(AppTheme.text)

                Text(
                    model.hasCustomPanelOrigin
                        ? text("settings.general.panelPosition.custom", "Custom position saved")
                        : text("settings.general.panelPosition.centered", "Centered on screen")
                )
                .font(AppFont.helper)
                .foregroundStyle(AppTheme.textFaint)
                .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 6)

            Button(text("settings.general.panelPosition.reset", "Center")) {
                model.resetPanelOrigin()
            }
            .buttonStyle(AppButtonStyle(.secondary))
            .disabled(!model.hasCustomPanelOrigin)
            .accessibilityIdentifier("settings.resetPanelPosition")
            .accessibilityLabel(Text(text(
                "settings.general.panelPosition.resetAccessibility",
                "Reset panel position to center"
            )))
        }
        .settingsRowPadding()
    }

    private var linkPreviewsRow: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(text("settings.general.linkPreviews", "Fetch Link Previews"))
                    .font(AppFont.row)
                    .foregroundStyle(AppTheme.text)

                Text(text(
                    "settings.general.linkPreviewsDetail",
                    "Load page title, preview image, and icon for public web links."
                ))
                .font(AppFont.helper)
                .foregroundStyle(AppTheme.textFaint)
                .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 6)

            settingsToggle(
                label: text("settings.general.linkPreviews", "Fetch Link Previews"),
                identifier: "settings.fetchLinkPreviews",
                isOn: Binding(
                    get: { model.fetchLinkPreviews },
                    set: { model.setFetchLinkPreviews($0) }
                )
            )
        }
        .settingsRowPadding()
    }

    private var launchAtLoginRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(text("settings.general.launchAtLogin", "Launch at Login"))
                        .font(AppFont.row)
                        .foregroundStyle(AppTheme.text)

                    Text(loginItemDescription)
                        .font(AppFont.helper)
                        .foregroundStyle(AppTheme.textFaint)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 6)

                settingsToggle(
                    label: text("settings.general.launchAtLogin", "Launch at Login"),
                    identifier: "settings.launchAtLogin",
                    isOn: Binding(
                        get: { model.launchAtLogin },
                        set: { model.setLaunchAtLogin($0) }
                    )
                )
                .disabled(!model.canLaunchAtLogin)
            }

            if model.loginItemRequiresApproval {
                Button(text("settings.general.openLoginItems", "Approve in System Settings")) {
                    model.openLoginItemSettings()
                }
                .buttonStyle(AppLinkButtonStyle())
                .accessibilityIdentifier("settings.openLoginItems")
                .accessibilityLabel(Text(text(
                    "settings.general.openLoginItems",
                    "Approve in System Settings"
                )))
            }

            if let message = model.loginItemErrorMessage {
                Text(message)
                    .font(AppFont.helper)
                    .foregroundStyle(AppTheme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .settingsRowPadding()
    }

    private var loginItemDescription: String {
        switch model.loginItemStatus {
        case .disabled:
            return text("settings.general.loginItem.disabled", "Launch at login is off")
        case .enabled:
            return text("settings.general.loginItem.enabled", "Icon will appear in the menu bar")
        case .requiresApproval:
            return text(
                "settings.general.loginItem.requiresApproval",
                "macOS is waiting for approval"
            )
        case .unavailable:
            return text(
                "settings.general.loginItem.unavailable",
                "Available after moving to Applications"
            )
        }
    }

    // MARK: - Updates

    private var updatesSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.labelToCard) {
            SectionLabel(sectionTitle(for: .updates))

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(updateTitle)
                        .font(AppFont.row)
                        .foregroundStyle(updateTitleColor)

                    Text(updateDetail)
                        .font(AppFont.helper)
                        .foregroundStyle(AppTheme.textSoft)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 6)

                Button(updatesButtonTitle) {
                    model.checkForUpdates()
                }
                .buttonStyle(AppButtonStyle(.secondary))
                .disabled(!model.canCheckForUpdates)
                .accessibilityIdentifier("settings.checkUpdates")
                .accessibilityLabel(Text(text("settings.updates.checkNow", "Check for Updates")))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(minHeight: 48)
            .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: AppRadius.card))
        }
    }

    private var updatesButtonTitle: String {
        model.updates.state == .checking
            ? text("settings.updates.checkingButton", "Checking…")
            : text("settings.updates.checkNow", "Check for Updates")
    }

    private var updateTitle: String {
        switch model.updates.state {
        case .preparing:
            return text("settings.updates.preparingTitle", "Preparing updates…")
        case .idle:
            return model.updates.isAvailable
                ? text("settings.updates.section", "Updates")
                : text("settings.updates.unavailableTitle", "Updates unavailable")
        case .checking:
            return text("settings.updates.checking", "Checking for updates…")
        case .upToDate:
            return text("settings.updates.upToDate", "Latest version installed")
        case let .available(version):
            return String(format: text("settings.updates.available", "Version %@ is available"), version)
        case .failed:
            return text("settings.updates.failedTitle", "Couldn't check for updates")
        }
    }

    private var updateTitleColor: Color {
        switch model.updates.state {
        case .available, .upToDate:
            return AppTheme.accent
        case .failed:
            return AppTheme.danger
        case .preparing, .idle, .checking:
            return AppTheme.text
        }
    }

    private var updateDetail: String {
        switch model.updates.state {
        case .preparing:
            return text(
                "settings.updates.preparingDetail",
                "Checking becomes available once setup finishes."
            )
        case .idle:
            if !model.updates.isAvailable {
                return text("update.error.unavailable", "Updates aren't available in this build.")
            }
            return model.updates.installedVersionDescription
        case .checking, .upToDate:
            return model.updates.installedVersionDescription
        case .available:
            return text(
                "settings.updates.availableDetail",
                "Confirm installation in the update window."
            )
        case let .failed(message):
            return message
        }
    }

    // MARK: - Helpers

    private func settingsToggle(label: String, identifier: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            EmptyView()
        }
        .appSwitch()
        .accessibilityIdentifier(identifier)
        .accessibilityLabel(Text(label))
    }

    private func text(_ key: String, _ fallback: String) -> String {
        appLocalized(key, fallback: fallback)
    }
}
