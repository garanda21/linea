import SwiftUI

struct Recents: View {
    let phone: Phone
    let prepare: (CallRecord) -> Void
    @State private var confirm = false
    @State private var missedOnly = false

    private var rows: [CallRecord] {
        missedOnly ? phone.records.filter { $0.kind == .missed } : phone.records
    }

    private var days: [(day: Date, items: [CallRecord])] {
        let calendar = Calendar.current
        var order: [Date] = []
        var groups: [Date: [CallRecord]] = [:]
        for item in rows {
            let day = calendar.startOfDay(for: item.date)
            if groups[day] == nil { order.append(day) }
            groups[day, default: []].append(item)
        }
        return order.map { ($0, groups[$0] ?? []) }
    }

    var body: some View {
        NavigationStack {
            List {
                Picker("Llamadas", selection: $missedOnly) {
                    Text("Todas").tag(false)
                    Text("Perdidas").tag(true)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(.init(top: 4, leading: 0, bottom: 4, trailing: 0))
                ForEach(days, id: \.day) { group in
                    Section {
                        ForEach(group.items) { item in
                            row(item)
                                .swipeActions {
                                    Button("Eliminar", systemImage: "trash", role: .destructive) {
                                        phone.replaceHistory(phone.records.filter { $0.id != item.id })
                                    }
                                }
                        }
                    } header: {
                        Text(title(for: group.day))
                    }
                }
            }
            .listStyle(.insetGrouped)
            .listRowSpacing(8)
            .scrollContentBackground(.hidden)
            .background(AmbientBackground())
            .overlay {
                if rows.isEmpty {
                    ContentUnavailableView(missedOnly ? "Sin llamadas perdidas" : "Sin llamadas recientes",
                                           systemImage: missedOnly ? "phone.badge.checkmark" : "clock")
                }
            }
            .navigationTitle("Recientes")
            .toolbar {
                Button("Borrar historial", systemImage: "trash") { confirm = true }
                    .disabled(phone.records.isEmpty)
                    .confirmationDialog("¿Borrar todo el historial de llamadas?", isPresented: $confirm, titleVisibility: .visible) {
                        Button("Borrar todo", role: .destructive) { phone.replaceHistory([]) }
                    }
            }
        }
    }

    private func title(for day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Hoy" }
        if calendar.isDateInYesterday(day) { return "Ayer" }
        let text = day.formatted(.dateTime.weekday(.wide).day().month(.wide))
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    private func row(_ item: CallRecord) -> some View {
        HStack(spacing: 12) {
            Image(systemName: item.kind.icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(item.kind.color)
                .frame(width: 42, height: 42)
                .background(item.kind.color.opacity(0.14), in: .circle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.number)
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(item.kind == .missed ? Color.red : Color.primary)
                HStack(spacing: 6) {
                    Text(item.kind.label)
                    Text("·")
                    Text(item.accountName).lineLimit(1)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 4) {
                Text(item.date, format: .dateTime.hour().minute())
                if let seconds = item.seconds {
                    Text(Duration.seconds(seconds), format: .time(pattern: .minuteSecond))
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            if Account.dialable(item.number), phone.lines.accounts.contains(where: { $0.id == item.accountID }) {
                Button("Llevar al teclado", systemImage: "circle.grid.3x3.fill") { prepare(item) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                    .frame(minWidth: 44, minHeight: 44)
            }
        }
    }
}
