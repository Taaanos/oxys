import Library
import SwiftUI

/// Shared stacking preset picker and custom gap controls used in Settings → General and the live Stacking popover.
struct StackingControls: View {
    @AppStorage(BurstSettings.gapKey) private var ruleRaw = StackRule.defaultRule.storageValue
    @AppStorage(BurstSettings.customValueKey) private var storedCustomValue = BurstSettings.defaultCustomValue
    @AppStorage(BurstSettings.customUnitKey) private var storedCustomUnitRaw = BurstSettings.defaultCustomUnit.rawValue

    /// Keeps the custom row visible while the user edits, even if a typed value temporarily equals a preset (e.g. `1 s`).
    @State private var editingCustom = false
    @FocusState private var customFieldFocused: Bool

    let label: String
    let subtitle: String?
    let compactPopover: Bool
    let onSubmit: (() -> Void)?

    init(label: String = "Stacking", subtitle: String? = nil, compactPopover: Bool = false, onSubmit: (() -> Void)? = nil) {
        self.label = label
        self.subtitle = subtitle
        self.compactPopover = compactPopover
        self.onSubmit = onSubmit
    }

    private var rule: StackRule {
        StackRule(storageValue: ruleRaw) ?? .defaultRule
    }

    private var customUnit: StackTimeUnit {
        StackTimeUnit(rawValue: storedCustomUnitRaw) ?? BurstSettings.defaultCustomUnit
    }

    private var showsCustomRow: Bool {
        editingCustom || rule.preset == .custom
    }

    private var presetSelection: Binding<StackRule.Preset> {
        Binding(
            get: { editingCustom ? .custom : rule.preset },
            set: { preset in
                if preset == .custom {
                    editingCustom = true
                    let unit = customUnit
                    let value = unit.clampedValue(storedCustomValue)
                    BurstSettings.setCustom(value: value, unit: unit)
                    BurstSettings.setRule(.gap(value: value, unit: unit))
                    customFieldFocused = true
                } else {
                    editingCustom = false
                    BurstSettings.setRule(StackRule.from(preset: preset, customValue: storedCustomValue, customUnit: customUnit))
                }
            }
        )
    }

    private var customValueBinding: Binding<Double> {
        Binding(
            get: {
                if case .gap(let value, _) = rule, showsCustomRow { return value }
                return customUnit.clampedValue(storedCustomValue)
            },
            set: { newValue in
                let unit = customUnit
                let clamped = unit.clampedValue(newValue)
                BurstSettings.setCustom(value: clamped, unit: unit)
                BurstSettings.setRule(.gap(value: clamped, unit: unit))
            }
        )
    }

    private var customUnitBinding: Binding<StackTimeUnit> {
        Binding(
            get: {
                if case .gap(_, let unit) = rule, showsCustomRow { return unit }
                return customUnit
            },
            set: { newUnit in
                let value = newUnit.clampedValue(customValueBinding.wrappedValue)
                BurstSettings.setCustom(value: value, unit: newUnit)
                BurstSettings.setRule(.gap(value: value, unit: newUnit))
            }
        )
    }

    @ViewBuilder
    private var presetOptions: some View {
        Text(StackRule.Preset.off.title).tag(StackRule.Preset.off)
        Divider()
        Text(StackRule.Preset.halfSecond.title).tag(StackRule.Preset.halfSecond)
        Text(StackRule.Preset.oneSecond.title).tag(StackRule.Preset.oneSecond)
        Text(StackRule.Preset.twoSeconds.title).tag(StackRule.Preset.twoSeconds)
        Text(StackRule.Preset.fiveSeconds.title).tag(StackRule.Preset.fiveSeconds)
        Divider()
        Text(StackRule.Preset.calendarDay.title).tag(StackRule.Preset.calendarDay)
        Text(StackRule.Preset.custom.title).tag(StackRule.Preset.custom)
    }

    var body: some View {
        Group {
            if compactPopover {
                LabeledContent(label) {
                    Picker(label, selection: presetSelection) { presetOptions }
                        .labelsHidden()
                        .frame(width: 146)
                }
            } else {
                Picker(selection: presetSelection) {
                    presetOptions
                } label: {
                    Text(label)
                    if let subtitle {
                        Text(subtitle)
                    }
                }
            }
        }
        .onAppear {
            editingCustom = (rule.preset == .custom)
        }
        .onChange(of: ruleRaw) { _, _ in
            if rule.preset != .custom && !customFieldFocused {
                editingCustom = false
            }
        }

        if showsCustomRow {
            LabeledContent("Custom gap") {
                HStack(spacing: 6) {
                    TextField("Gap", value: customValueBinding, format: .number.grouping(.never).precision(.fractionLength(0...3)))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 68)
                        .focused($customFieldFocused)
                        .onSubmit { onSubmit?() }
                        .accessibilityLabel("Custom stack gap value")
                    Picker("Unit", selection: customUnitBinding) {
                        ForEach(StackTimeUnit.allCases, id: \.self) { unit in
                            Text(unit.pickerTitle).tag(unit)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 72)
                    .accessibilityLabel("Custom stack gap unit")
                }
            }
        }
    }
}

/// `⌥B`: live stacking popover anchored to the toolbar button, so Grid and Filmstrip restack as you change the rule.
struct StackingPopover: View {
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Stacking").font(.headline)
            StackingControls(label: "Group by", compactPopover: true, onSubmit: close)
        }
        .padding(14)
        .frame(width: 268)
        .onExitCommand(perform: close)
    }
}
