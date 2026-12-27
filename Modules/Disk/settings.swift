//
//  settings.swift
//  Disk
//
//  Created by Serhiy Mytrovtsiy on 12/05/2020.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import Kit

var textWidgetHelp = """
<h2>Description</h2>
You can use a combination of any of the variables.
<h3>Examples:</h3>
<ul>
<li>$capacity.free/$capacity.total</li>
<li>Free: $capacity.free ($percentage.used)</li>
<li>Used: $capacity.used ($percentage.used)</li>
</ul>
<h2>Available variables</h2>
<ul>
<li><b>$capacity.free</b>: <small>Free space of active drive.</small></li>
<li><b>$capacity.used</b>: <small>Used space of active drive.</small></li>
<li><b>$capacity.total</b>: <small>Total space of active drive.</small></li>
<li><b>$percentage.free</b>: <small>Free space (percentage) of active drive.</small></li>
<li><b>$percentage.used</b>: <small>Used space (percentage) of active drive.</small></li>
</ul>
"""

extension drive {
    var displayName: String {
        let name = self.mediaName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        return self.BSDName.isEmpty ? "–" : self.BSDName
    }
}

struct DiskSelection {
    static let key = "Disk_disks"
    let ids: [String]
    let legacyName: String
    
    static var stored: DiskSelection {
        DiskSelection(
            ids: Store.shared.array(key: Self.key, defaultValue: []) as? [String] ?? [],
            legacyName: Store.shared.string(key: "Disk_disk", defaultValue: "")
        )
    }
    
    static func selected(from disks: [drive]) -> [drive] {
        Self.stored.resolve(disks)
    }
    
    static func labels(for disks: [drive]) -> [String: String] {
        let limit = 6
        var labels = [String: String]()
        var used = Set<String>()
        for disk in disks where labels[disk.uuid] == nil {
            let name = disk.displayName
            let base = name == "Macintosh HD" ? "MacHD" : String(name.filter { !$0.isWhitespace }.prefix(limit))
            var label = base
            var number = 1
            while !used.insert(label.lowercased()).inserted {
                number += 1
                let suffix = String(number)
                label = String(base.prefix(max(0, limit - suffix.count))) + suffix
            }
            labels[disk.uuid] = label
        }
        return labels
    }
    
    func resolve(_ disks: [drive]) -> [drive] {
        var seen = Set<String>()
        let mounted = self.ids.compactMap { id -> drive? in
            guard seen.insert(id).inserted else { return nil }
            return disks.first { $0.uuid == id }
        }
        if !mounted.isEmpty { return mounted }
        if self.ids.isEmpty, !self.legacyName.isEmpty, let legacy = disks.first(where: { $0.mediaName == self.legacyName }) {
            return [legacy]
        }
        // The startup volume is a temporary fallback. Keep detached volume IDs for reconnection.
        guard let root = disks.first(where: { $0.root }) else { return [] }
        return [root]
    }
    
    func toggling(_ id: String, in disks: [drive]) -> [String] {
        let visible = self.resolve(disks).map { $0.uuid }
        var selection = self.ids + visible.filter { !self.ids.contains($0) }
        if visible.contains(id) {
            guard visible.count > 1 else { return self.ids }
            selection.removeAll { $0 == id }
        } else if disks.contains(where: { $0.uuid == id }) {
            selection.append(id)
        }
        return selection
    }
    
    static func migratedWidgets(_ raw: String) -> String {
        let widgets = raw.split(separator: ",")
        guard widgets.contains("sensors") else { return raw }
        var seen = Set<Substring>()
        let remaining = widgets.filter { $0 != "sensors" && seen.insert($0).inserted }
        return remaining.isEmpty ? "mini" : remaining.joined(separator: ",")
    }
    
    static func migrateWidgets() {
        let raw = Store.shared.string(key: "Disk_widget", defaultValue: "")
        let updated = Self.migratedWidgets(raw)
        if raw != updated {
            Store.shared.set(key: "Disk_widget", value: updated)
        }
    }
}

internal class Settings: NSStackView, Settings_v, NSTextFieldDelegate {
    private let title: String
    
    private var removableState: Bool = false
    private var updateIntervalValue: Int = 10
    private var updateSMARTIntervalValue: Int = 30
    private var numberOfProcesses: Int = 5
    private var baseValue: String = "byte"
    private var speedUnitValue: String = NetworkSpeedUnitAuto
    private var SMARTState: Bool = true
    private var ATASMARTState: Bool = false
    private var textValue: String = "$capacity.free/$capacity.total"
    
    public var selectedDiskHandler: () -> Void = {}
    public var callback: (() -> Void) = {}
    public var setInterval: ((_ value: Int) -> Void) = {_ in }
    public var setSMARTInterval: ((_ value: Int) -> Void) = {_ in }
    public var callbackWhenUpdateNumberOfProcesses: (() -> Void) = {}
    
    private let button = NSPopUpButton(frame: .zero, pullsDown: true)
    private var list: [drive] = []
    
    private let textWidgetHelpPanel: HelpHUD = HelpHUD(textWidgetHelp)
    
    public init(_ module: ModuleType) {
        self.title = module.stringValue
        
        self.removableState = Store.shared.bool(key: "\(self.title)_removable", defaultValue: self.removableState)
        self.updateIntervalValue = Store.shared.int(key: "\(self.title)_updateInterval", defaultValue: self.updateIntervalValue)
        self.updateSMARTIntervalValue = Store.shared.int(key: "\(self.title)_updateSMARTInterval", defaultValue: self.updateSMARTIntervalValue)
        self.numberOfProcesses = Store.shared.int(key: "\(self.title)_processes", defaultValue: self.numberOfProcesses)
        self.baseValue = Store.shared.string(key: "\(self.title)_base", defaultValue: self.baseValue)
        self.speedUnitValue = networkSpeedUnit(from: Store.shared.string(key: "\(self.title)_speedUnit", defaultValue: self.speedUnitValue)).key
        self.SMARTState = Store.shared.bool(key: "\(self.title)_SMART", defaultValue: self.SMARTState)
        self.ATASMARTState = Store.shared.bool(key: "\(self.title)_ATASMART", defaultValue: self.ATASMARTState)
        self.textValue = Store.shared.string(key: "\(self.title)_textWidgetValue", defaultValue: self.textValue)
        
        super.init(frame: NSRect.zero)
        
        self.button.autoenablesItems = false
        (self.button.cell as? NSPopUpButtonCell)?.altersStateOfSelectedItem = false
        self.button.widthAnchor.constraint(lessThanOrEqualToConstant: 250).isActive = true
        self.orientation = .vertical
        self.spacing = Constants.Settings.margin
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public func load(widgets: [widget_t]) {
        self.subviews.forEach{ $0.removeFromSuperview() }
        
        self.addArrangedSubview(PreferencesSection([
            PreferencesRow(localizedString("Update interval"), component: self.selectView(
                action: #selector(self.changeUpdateInterval),
                items: ReaderUpdateIntervals,
                selected: "\(self.updateIntervalValue)"
            ))
        ]))
        
        self.addArrangedSubview(PreferencesSection([
            PreferencesRow(localizedString("Number of top processes"), component: self.selectView(
                action: #selector(self.changeNumberOfProcesses),
                items: NumbersOfProcesses.map{ KeyValue_t(key: "\($0)", value: "\($0)") },
                selected: "\(self.numberOfProcesses)"
            ))
        ]))
        
        self.updateDiskButton()
        self.addArrangedSubview(PreferencesSection([
            PreferencesRow(localizedString("Disk to show"), component: self.button),
            PreferencesRow(localizedString("Show removable disks"), component: self.switchView(
                action: #selector(self.toggleRemovable),
                state: self.removableState
            ))
        ]))
        
        if widgets.contains(where: { $0 == .speed }) {
            self.addArrangedSubview(PreferencesSection([
                PreferencesRow(localizedString("Base"), component: self.selectView(
                    action: #selector(self.toggleBase),
                    items: SpeedBase,
                    selected: self.baseValue
                )),
                PreferencesRow(localizedString("Units"), component: self.selectView(
                    action: #selector(self.toggleSpeedUnit),
                    items: NetworkSpeedUnits,
                    selected: self.speedUnitValue
                ))
            ]))
        }
        
        self.addArrangedSubview(PreferencesSection(title: "SMART", [
            PreferencesRow("SMART", component: self.switchView(
                action: #selector(self.toggleSMART),
                state: self.SMARTState
            )),
            PreferencesRow(localizedString("Update interval"), component: self.selectView(
                action: #selector(self.changeSMARTUpdateInterval),
                items: ReaderUpdateIntervals,
                selected: "\(self.updateSMARTIntervalValue)"
            )),
            PreferencesRow("ATA SMART", component: self.switchView(
                action: #selector(self.toggleATASMART),
                state: self.ATASMARTState
            ))
        ]))
        
        if widgets.contains(where: { $0 == .text }) {
            let textField = self.inputField(id: "text", value: self.textValue, placeholder: localizedString("This will be visible in the text widget"))
            self.addArrangedSubview(PreferencesSection([
                PreferencesRow(localizedString("Text widget value"), component: textField) { [weak self] in
                    self?.textWidgetHelpPanel.show()
                }
            ]))
        }
    }
    
    internal func setList(_ list: Disks) {
        DispatchQueue.main.async {
            let disks = list.array
            guard !self.list.elementsEqual(disks, by: { $0.uuid == $1.uuid && $0.mediaName == $1.mediaName && $0.BSDName == $1.BSDName }) else { return }
            self.list = disks
            self.updateDiskButton()
        }
    }
    
    private func updateDiskButton() {
        let selected = DiskSelection.selected(from: self.list)
        let names = selected.map { $0.displayName }
        let title = names.count > 1 ? "\(names[0]) +\(names.count - 1)" : names.first ?? "–"
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: ""))
        for disk in self.list {
            var name = disk.displayName
            if !disk.BSDName.isEmpty && self.list.contains(where: { $0.displayName == name && $0.uuid != disk.uuid }) {
                name += " (\(disk.BSDName))"
            }
            let item = NSMenuItem(title: name, action: #selector(self.handleSelection), keyEquivalent: "")
            item.target = self
            item.representedObject = disk.uuid
            let checked = selected.contains { $0.uuid == disk.uuid }
            item.state = checked ? .on : .off
            item.isEnabled = !checked || selected.count > 1
            menu.addItem(item)
        }
        self.button.menu = menu
        self.button.toolTip = names.joined(separator: ", ")
        self.button.isEnabled = !self.list.isEmpty
    }
    
    private func inputField(id: String, value: String, placeholder: String) -> NSView {
        let field: NSTextField = NSTextField()
        field.identifier = NSUserInterfaceItemIdentifier(id)
        field.widthAnchor.constraint(equalToConstant: 250).isActive = true
        field.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        field.textColor = .textColor
        field.isEditable = true
        field.isSelectable = true
        field.usesSingleLineMode = true
        field.maximumNumberOfLines = 1
        field.focusRingType = .none
        field.stringValue = value
        field.delegate = self
        field.placeholderString = placeholder
        return field
    }
    
    @objc private func changeNumberOfProcesses(_ sender: NSMenuItem) {
        if let value = Int(sender.title) {
            self.numberOfProcesses = value
            Store.shared.set(key: "\(self.title)_processes", value: value)
            self.callbackWhenUpdateNumberOfProcesses()
        }
    }
    @objc private func handleSelection(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        let ids = DiskSelection.stored.toggling(id, in: self.list)
        Store.shared.set(key: DiskSelection.key, value: ids)
        self.updateDiskButton()
        self.selectedDiskHandler()
    }
    @objc private func toggleRemovable(_ sender: NSControl) {
        self.removableState = controlState(sender)
        Store.shared.set(key: "\(self.title)_removable", value: self.removableState)
        self.callback()
    }
    @objc private func changeUpdateInterval(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String, let value = Int(key) else { return }
        self.setUpdateInterval(value: value)
    }
    @objc private func changeSMARTUpdateInterval(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String, let value = Int(key) else { return }
        self.updateSMARTIntervalValue = value
        Store.shared.set(key: "\(self.title)_updateSMARTInterval", value: value)
        self.setSMARTInterval(value)
    }
    public func setUpdateInterval(value: Int) {
        self.updateIntervalValue = value
        Store.shared.set(key: "\(self.title)_updateInterval", value: value)
        self.setInterval(value)
    }
    
    @objc private func toggleBase(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        self.baseValue = key
        Store.shared.set(key: "\(self.title)_base", value: self.baseValue)
    }
    @objc private func toggleSpeedUnit(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        self.speedUnitValue = networkSpeedUnit(from: key).key
        Store.shared.set(key: "\(self.title)_speedUnit", value: self.speedUnitValue)
    }
    @objc private func toggleSMART(_ sender: NSControl) {
        self.SMARTState = controlState(sender)
        Store.shared.set(key: "\(self.title)_SMART", value: self.SMARTState)
        self.callback()
    }
    @objc private func toggleATASMART(_ sender: NSControl) {
        self.ATASMARTState = controlState(sender)
        Store.shared.set(key: "\(self.title)_ATASMART", value: self.ATASMARTState)
        self.callback()
    }
    
    func controlTextDidChange(_ notification: Notification) {
        if let field = notification.object as? NSTextField {
            if field.identifier == NSUserInterfaceItemIdentifier("text") {
                self.textValue = field.stringValue
                Store.shared.set(key: "\(self.title)_textWidgetValue", value: self.textValue)
            }
        }
    }
}
