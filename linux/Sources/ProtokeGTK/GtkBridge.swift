import CGtk
import Foundation

typealias Widget = UnsafeMutablePointer<GtkWidget>

func gtkOpaque(_ widget: Widget) -> OpaquePointer { OpaquePointer(widget) }
func gtkTyped<T>(_ widget: Widget) -> UnsafeMutablePointer<T> {
    UnsafeMutablePointer<T>(OpaquePointer(widget))
}

private final class Callback {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
}

private let emit: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void = { _, data in
    if let data { Unmanaged<Callback>.fromOpaque(data).takeUnretainedValue().run() }
}

private let notify: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void = {
    _, _, data in
    if let data { Unmanaged<Callback>.fromOpaque(data).takeUnretainedValue().run() }
}

func onSignal<T>(_ object: UnsafeMutablePointer<T>, _ signal: String, _ action: @escaping () -> Void) {
    let data = Unmanaged.passRetained(Callback(action)).toOpaque()
    g_signal_connect_data(UnsafeMutableRawPointer(object), signal, unsafeBitCast(emit, to: GCallback.self),
                          data, { data, _ in
                              if let data { Unmanaged<Callback>.fromOpaque(data).release() }
                          }, GConnectFlags(rawValue: 0))
}

func onGTK(_ action: @escaping () -> Void) {
    let data = Unmanaged.passRetained(Callback(action)).toOpaque()
    g_idle_add_full(G_PRIORITY_DEFAULT_IDLE, { data in
        if let data { Unmanaged<Callback>.fromOpaque(data).takeUnretainedValue().run() }
        return 0
    }, data, { data in
        if let data { Unmanaged<Callback>.fromOpaque(data).release() }
    })
}

private final class DragCallback {
    let run: (Double, Double) -> Void
    init(_ run: @escaping (Double, Double) -> Void) { self.run = run }
}

func onDrag(_ gesture: OpaquePointer, _ signal: String, _ action: @escaping (Double, Double) -> Void) {
    let data = Unmanaged.passRetained(DragCallback(action)).toOpaque()
    let callback: @convention(c) (OpaquePointer?, Double, Double, UnsafeMutableRawPointer?) -> Void = { _, x, y, data in
        if let data { Unmanaged<DragCallback>.fromOpaque(data).takeUnretainedValue().run(x, y) }
    }
    g_signal_connect_data(UnsafeMutableRawPointer(gesture), signal, unsafeBitCast(callback, to: GCallback.self),
                         data, { data, _ in
                             if let data { Unmanaged<DragCallback>.fromOpaque(data).release() }
                         }, GConnectFlags(rawValue: 0))
}

func vertical(_ spacing: Int32 = 12) -> Widget { gtk_box_new(GTK_ORIENTATION_VERTICAL, spacing) }
func horizontal(_ spacing: Int32 = 8) -> Widget { gtk_box_new(GTK_ORIENTATION_HORIZONTAL, spacing) }

func append(_ parent: Widget, _ children: Widget...) {
    for child in children { gtk_box_append(gtkTyped(parent), child) }
}

func clearBox(_ parent: Widget) {
    while let child = gtk_widget_get_first_child(parent) { gtk_box_remove(gtkTyped(parent), child) }
}

func add(_ parent: Widget, _ children: [Widget]) {
    for child in children { gtk_box_append(gtkTyped(parent), child) }
}

func sensitive(_ widget: Widget, _ enabled: Bool) { gtk_widget_set_sensitive(widget, enabled ? 1 : 0) }
func visible(_ widget: Widget, _ shown: Bool) { gtk_widget_set_visible(widget, shown ? 1 : 0) }
func hint(_ widget: Widget, _ text: String) -> Widget { gtk_widget_set_tooltip_text(widget, text); return widget }

/// A quiet explanatory line.
func note(_ text: String, warning: Bool = false) -> Widget {
    let label = textLabel(text, wrap: true)
    gtk_label_set_width_chars(gtkOpaque(label), 24)
    gtk_label_set_max_width_chars(gtkOpaque(label), 40)
    gtk_widget_add_css_class(label, "caption")
    gtk_widget_add_css_class(label, warning ? "warning" : "dim-label")
    return label
}

func spinner() -> Widget {
    let widget = gtk_spinner_new()!
    gtk_widget_set_halign(widget, GTK_ALIGN_START)
    gtk_spinner_start(gtkOpaque(widget))
    return widget
}

func iconButton(_ icon: String, _ label: String, action: @escaping () -> Void) -> Widget {
    let widget = gtk_button_new_from_icon_name(icon)!
    name(widget, label)
    onSignal(widget, "clicked", action)
    return widget
}

/// What a screen reader says, and the tooltip.
func name(_ widget: Widget, _ label: String) {
    gtk_widget_set_tooltip_text(widget, label)
    var property = GTK_ACCESSIBLE_PROPERTY_LABEL
    var value = GValue()
    g_value_init(&value, GType(16 << 2)) // G_TYPE_STRING
    g_value_set_string(&value, label)
    gtk_accessible_update_property_value(OpaquePointer(widget), 1, &property, &value)
    g_value_unset(&value)
}

/// One choice out of a few, side by side.
func segmented(_ choices: [(key: String, title: String)], selected: String, change: @escaping (String) -> Void) -> Widget {
    let row = horizontal(0)
    gtk_widget_add_css_class(row, "linked")
    var first: Widget?
    for choice in choices {
        let control = gtk_toggle_button_new_with_label(choice.title)!
        if let first { gtk_toggle_button_set_group(gtkTyped(control), gtkTyped(first)) } else { first = control }
        gtk_toggle_button_set_active(gtkTyped(control), choice.key == selected ? 1 : 0)
        onSignal(control, "toggled") {
            if gtk_toggle_button_get_active(gtkTyped(control)) != 0 { onGTK { change(choice.key) } }
        }
        append(row, control)
    }
    return row
}

/// A titled group of controls, with an explanation below it.
func section(_ title: String, _ widgets: [Widget], footer: String? = nil) -> Widget {
    let group = vertical(8)
    if !title.isEmpty { append(group, heading(title, style: "heading")) }
    add(group, widgets)
    if let footer { append(group, note(footer)) }
    gtk_widget_set_margin_bottom(group, 10)
    return group
}

func disclosure(_ title: String, _ widgets: [Widget], open: Bool = false, change: ((Bool) -> Void)? = nil) -> Widget {
    let expander = gtk_expander_new(title)!
    let content = vertical(8)
    gtk_widget_set_margin_top(content, 6)
    add(content, widgets)
    gtk_expander_set_child(gtkOpaque(expander), content)
    gtk_expander_set_expanded(gtkOpaque(expander), open ? 1 : 0)
    if let change { onSignal(expander, "activate") { onGTK { change(gtk_expander_get_expanded(gtkOpaque(expander)) != 0) } } }
    return expander
}

/// A header button whose popover lists actions.
func menuButton(_ icon: String, _ label: String, _ actions: [(title: String, run: () -> Void)]) -> Widget {
    let control = gtk_menu_button_new()!
    gtk_menu_button_set_icon_name(gtkOpaque(control), icon)
    name(control, label)
    let popover = gtk_popover_new()!
    let list = vertical(2)
    for action in actions {
        let item = button(action.title) {
            gtk_popover_popdown(gtkTyped(popover))
            action.run()
        }
        gtk_widget_add_css_class(item, "flat")
        if let label = gtk_button_get_child(gtkTyped(item)) { gtk_widget_set_halign(label, GTK_ALIGN_START) }
        append(list, item)
    }
    gtk_popover_set_child(gtkTyped(popover), list)
    gtk_menu_button_set_popover(gtkOpaque(control), popover)
    return control
}

func margin(_ widget: Widget, _ size: Int32) {
    gtk_widget_set_margin_top(widget, size)
    gtk_widget_set_margin_bottom(widget, size)
    gtk_widget_set_margin_start(widget, size)
    gtk_widget_set_margin_end(widget, size)
}

func heading(_ title: String, style: String = "title-2") -> Widget {
    let label = textLabel(title)
    gtk_widget_add_css_class(label, style)
    return label
}

func textLabel(_ value: String, wrap: Bool = false) -> Widget {
    let label = gtk_label_new(value)!
    gtk_label_set_xalign(gtkOpaque(label), 0)
    if wrap {
        gtk_label_set_wrap(gtkOpaque(label), 1)
        gtk_label_set_wrap_mode(gtkOpaque(label), PANGO_WRAP_WORD_CHAR)
        gtk_label_set_max_width_chars(gtkOpaque(label), 40)
    }
    return label
}

func button(_ title: String, primary: Bool = false, enabled: Bool = true, action: @escaping () -> Void) -> Widget {
    let widget = gtk_button_new_with_label(title)!
    if primary { gtk_widget_add_css_class(widget, "suggested-action") }
    gtk_widget_set_sensitive(widget, enabled ? 1 : 0)
    onSignal(widget, "clicked", action)
    return widget
}

func toggle(_ title: String, _ enabled: Bool, change: @escaping (Bool) -> Void) -> Widget {
    let widget = gtk_check_button_new_with_label(title)!
    gtk_check_button_set_active(gtkTyped(widget), enabled ? 1 : 0)
    onSignal(widget, "toggled") { change(gtk_check_button_get_active(gtkTyped(widget)) != 0) }
    return widget
}

func menu(_ choices: [(key: String, title: String)], selected: String,
          change: @escaping (String) -> Void) -> Widget {
    let titles = gtk_string_list_new(nil)!
    for choice in choices {
        gtk_string_list_append(titles, choice.title)
    }
    // The dropdown takes ownership of its string list.
    let picker = gtk_drop_down_new(titles, nil)!
    gtk_drop_down_set_selected(gtkOpaque(picker), UInt32(choices.firstIndex { $0.key == selected } ?? 0))
    let data = Unmanaged.passRetained(Callback {
        let index = Int(gtk_drop_down_get_selected(gtkOpaque(picker)))
        if choices.indices.contains(index) { change(choices[index].key) }
    }).toOpaque()
    g_signal_connect_data(UnsafeMutableRawPointer(picker), "notify::selected",
                          unsafeBitCast(notify, to: GCallback.self), data, { data, _ in
                              if let data { Unmanaged<Callback>.fromOpaque(data).release() }
                          }, GConnectFlags(rawValue: 0))
    return picker
}

func field(_ label: String, _ widget: Widget) -> Widget {
    let row = horizontal()
    let title = textLabel(label)
    gtk_label_set_mnemonic_widget(gtkOpaque(title), widget)
    gtk_widget_set_size_request(title, 118, -1)
    gtk_widget_set_hexpand(widget, 1)
    append(row, title, widget)
    return row
}

func entry(_ content: String) -> Widget {
    let widget = gtk_entry_new()!
    gtk_editable_set_text(gtkOpaque(widget), content)
    return widget
}

func value(_ widget: Widget) -> String {
    gtk_editable_get_text(gtkOpaque(widget)).map(String.init(cString:)) ?? ""
}

func colourButton(_ title: String, _ hex: String, change: @escaping (String) -> Void) -> Widget {
    let control = gtk_color_button_new()!
    gtk_color_button_set_title(gtkOpaque(control), title)
    gtk_color_chooser_set_use_alpha(gtkOpaque(control), 0)
    setColour(control, hex)
    onSignal(control, "color-set") {
        var colour = GdkRGBA()
        gtk_color_chooser_get_rgba(gtkOpaque(control), &colour)
        func byte(_ component: Float) -> Int { Int((component * 255).rounded()) }
        change(String(format: "#%02X%02X%02X", byte(colour.red), byte(colour.green), byte(colour.blue)))
    }
    return control
}

func setColour(_ widget: Widget, _ hex: String) {
    var colour = GdkRGBA()
    if gdk_rgba_parse(&colour, hex) != 0 { gtk_color_chooser_set_rgba(gtkOpaque(widget), &colour) }
}

func rangeField(_ label: String, value: Double, range: ClosedRange<Double>, format: @escaping (Double) -> String,
                change: @escaping (Double) -> Void) -> Widget {
    let input = gtk_scale_new_with_range(GTK_ORIENTATION_HORIZONTAL, range.lowerBound, range.upperBound, 0.01)!
    gtk_scale_set_draw_value(gtkTyped(input), 0)
    gtk_range_set_value(gtkTyped(input), value)
    let readout = textLabel(format(gtk_range_get_value(gtkTyped(input))))
    gtk_widget_set_size_request(readout, 48, -1)
    gtk_label_set_xalign(gtkOpaque(readout), 1)
    onSignal(input, "value-changed") {
        let number = gtk_range_get_value(gtkTyped(input))
        gtk_label_set_text(gtkOpaque(readout), format(number))
        change(number)
    }
    let row = field(label, input)
    append(row, readout)
    return row
}

func settingsCard(_ widgets: Widget...) -> Widget {
    let frame = gtk_frame_new(nil)!
    let content = vertical(8)
    margin(content, 12)
    for widget in widgets { append(content, widget) }
    gtk_frame_set_child(gtkTyped(frame), content)
    return frame
}

func scrollPanel(_ content: Widget) -> Widget {
    let scroll = gtk_scrolled_window_new()!
    gtk_scrolled_window_set_policy(gtkOpaque(scroll), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
    gtk_scrolled_window_set_child(gtkOpaque(scroll), content)
    gtk_widget_set_vexpand(scroll, 1)
    return scroll
}

func panelWindow(_ parent: Widget, title: String, width: Int32, height: Int32) -> Widget {
    let window = gtk_window_new()!
    gtk_window_set_title(gtkTyped(window), title)
    gtk_window_set_default_size(gtkTyped(window), width, height)
    gtk_window_set_transient_for(gtkTyped(window), gtkTyped(parent))
    gtk_window_set_destroy_with_parent(gtkTyped(window), 1)
    gtk_window_set_modal(gtkTyped(window), 1)
    return window
}

func presentPanel(_ window: Widget, ownedBy panel: AnyObject) {
    // GTK owns the window. Keep its Swift controller alive until the window is finalized.
    g_object_set_data_full(gtkTyped(window), "protoke-panel", Unmanaged.passRetained(panel).toOpaque()) { data in
        if let data { Unmanaged<AnyObject>.fromOpaque(data).release() }
    }
    gtk_window_present(gtkTyped(window))
}

private final class PickResponse {
    let finish: ([String]) -> Void
    init(_ finish: @escaping ([String]) -> Void) { self.finish = finish }
}

private let fileResponse: @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafeMutableRawPointer?) -> Void = {
    sender, code, data in
    guard let sender, let data else { return }
    let callback = Unmanaged<PickResponse>.fromOpaque(data).takeUnretainedValue().finish
    var paths: [String] = []
    if code == GTK_RESPONSE_ACCEPT.rawValue, let files = gtk_file_chooser_get_files(OpaquePointer(sender)) {
        for index in 0..<g_list_model_get_n_items(files) {
            guard let item = g_list_model_get_item(files, index) else { continue }
            if let path = g_file_get_path(OpaquePointer(item)) {
                paths.append(URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath().path)
                g_free(path)
            }
            g_object_unref(item)
        }
        g_object_unref(UnsafeMutableRawPointer(files))
    }
    gtk_native_dialog_destroy(sender.assumingMemoryBound(to: GtkNativeDialog.self))
    g_object_unref(sender)
    callback(paths)
}

func pick(_ parent: Widget, title: String, folders: Bool = false, multiple: Bool = false,
          extensions: [String] = [], finish: @escaping ([String]) -> Void) {
    guard let dialog = gtk_file_chooser_native_new(title, gtkTyped(parent),
                                                  folders ? GTK_FILE_CHOOSER_ACTION_SELECT_FOLDER : GTK_FILE_CHOOSER_ACTION_OPEN,
                                                  "Select", "Cancel") else { return }
    gtk_file_chooser_set_select_multiple(dialog, multiple ? 1 : 0)
    if !extensions.isEmpty, let filter = gtk_file_filter_new() {
        gtk_file_filter_set_name(filter, "Supported files")
        for suffix in extensions {
            gtk_file_filter_add_suffix(filter, suffix)
        }
        gtk_file_chooser_add_filter(dialog, filter)
        g_object_unref(UnsafeMutableRawPointer(filter))
    }
    let data = Unmanaged.passRetained(PickResponse(finish)).toOpaque()
    g_signal_connect_data(UnsafeMutableRawPointer(dialog), "response", unsafeBitCast(fileResponse, to: GCallback.self),
                          data, { data, _ in
                              if let data { Unmanaged<PickResponse>.fromOpaque(data).release() }
                          }, GConnectFlags(rawValue: 0))
    gtk_native_dialog_show(UnsafeMutablePointer<GtkNativeDialog>(dialog))
}

private final class StudioDialogResponse {
    let choose: (Int) -> Void
    init(_ choose: @escaping (Int) -> Void) { self.choose = choose }
}

func showDialog(_ parent: Widget, title: String, text: String, actions: [String], choose: @escaping (Int) -> Void) {
    let message = textLabel(text, wrap: true)
    gtk_label_set_max_width_chars(gtkOpaque(message), 47)
    showDialog(parent, title: title, content: message, actions: actions,
               defaultResponse: GTK_RESPONSE_CANCEL.rawValue, choose: choose)
}

func askPresetName(_ parent: Widget, title: String, save: @escaping (String) -> Void) {
    let name = entry("")
    gtk_entry_set_max_length(gtkTyped(name), 48)
    gtk_entry_set_activates_default(gtkTyped(name), 1)
    showDialog(parent, title: title, content: field("Preset name", name), actions: ["Save"], defaultResponse: 0) { _ in
        save(value(name).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

func showDialog(_ parent: Widget, title: String, content: Widget, actions: [String],
                        defaultResponse: Int32, choose: @escaping (Int) -> Void) {
    let dialog = gtk_dialog_new()!
    gtk_window_set_title(gtkTyped(dialog), title)
    gtk_window_set_transient_for(gtkTyped(dialog), gtkTyped(parent))
    gtk_window_set_destroy_with_parent(gtkTyped(dialog), 1)
    gtk_window_set_modal(gtkTyped(dialog), 1)
    margin(content, 20)
    if let area = gtk_dialog_get_content_area(gtkTyped(dialog)) { append(area, content) }
    gtk_dialog_add_button(gtkTyped(dialog), "Cancel", GTK_RESPONSE_CANCEL.rawValue)
    for (index, action) in actions.enumerated() {
        gtk_dialog_add_button(gtkTyped(dialog), action, Int32(index))
    }
    gtk_dialog_set_default_response(gtkTyped(dialog), defaultResponse)
    let data = Unmanaged.passRetained(StudioDialogResponse(choose)).toOpaque()
    let response: @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafeMutableRawPointer?) -> Void = { sender, code, data in
        guard let sender, let data else { return }
        let choose = Unmanaged<StudioDialogResponse>.fromOpaque(data).takeUnretainedValue().choose
        if code >= 0 { choose(Int(code)) }
        gtk_window_destroy(sender.assumingMemoryBound(to: GtkWindow.self))
    }
    g_signal_connect_data(UnsafeMutableRawPointer(dialog), "response", unsafeBitCast(response, to: GCallback.self),
                         data, { data, _ in
                             if let data { Unmanaged<StudioDialogResponse>.fromOpaque(data).release() }
                         }, GConnectFlags(rawValue: 0))
    gtk_window_present(gtkTyped(dialog))
}
