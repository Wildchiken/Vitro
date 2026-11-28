import SwiftUI

/// Location setting rows for a `Form` section (port of `LocationSetting` in SettingsDialog.tsx),
/// bound to the container's `AppSettings.location`.
///
/// - Chinese device language: province → city menus (a province is required; "None" clears it).
/// - Otherwise: a row that pushes a searchable country/region list (requires an enclosing
///   `NavigationStack`, as usual for a settings `Form`).
struct LocationSettingsView: View {
    @Environment(\.appContainer) private var container
    private var settings: AppSettings { container.settings }

    var body: some View {
        Group {
            if LocationCatalog.usesChinaPicker {
                chinaPickers
            } else {
                NavigationLink {
                    RegionPickerList()
                } label: {
                    LabeledContent {
                        Text(currentRegionName)
                    } label: {
                        Label {
                            Text(tr("locationRegionLabel"))
                        } icon: {
                            Image(systemName: "mappin.and.ellipse")
                                .foregroundStyle(Color.secondaryText)
                        }
                    }
                }
            }
        }
        .onAppear(perform: sanitizeStoredLocation)
    }

    // MARK: China mode

    @ViewBuilder
    private var chinaPickers: some View {
        let province = LocationCatalog.province(settings.location?.region == "CN" ? settings.location?.province : nil)

        Picker(selection: provinceBinding) {
            Text(tr("locationNone")).tag(String?.none)
            ForEach(LocationCatalog.provinces) { item in
                Text(item.name).tag(Optional(item.code))
            }
        } label: {
            Label {
                Text(tr("locationProvinceLabel"))
            } icon: {
                Image(systemName: "mappin.and.ellipse")
                    .foregroundStyle(Color.secondaryText)
            }
        }

        Picker(selection: cityBinding) {
            Text(province == nil ? tr("locationNone") : tr("locationCityAll")).tag(String?.none)
            ForEach(province?.cities ?? []) { item in
                Text(item.name).tag(Optional(item.code))
            }
        } label: {
            Label {
                Text(tr("locationCityLabel"))
            } icon: {
                Image(systemName: "building.2")
                    .foregroundStyle(Color.secondaryText)
            }
        }
        .disabled(province?.cities.isEmpty ?? true)
    }

    private var provinceBinding: Binding<String?> {
        Binding {
            let location = settings.location
            return location?.region == "CN" ? LocationCatalog.province(location?.province)?.code : nil
        } set: { code in
            let current = settings.location
            guard code != current?.province || current?.region != "CN" else { return }
            settings.location = code.flatMap {
                LocationCatalog.normalize(UserLocation(region: "CN", province: $0))
            }
        }
    }

    private var cityBinding: Binding<String?> {
        Binding {
            let location = settings.location
            guard location?.region == "CN", LocationCatalog.province(location?.province) != nil else { return nil }
            return location?.city
        } set: { code in
            guard let location = settings.location, location.region == "CN",
                  let province = LocationCatalog.province(location.province) else { return }
            settings.location = LocationCatalog.normalize(
                UserLocation(region: "CN", province: province.code, city: code)
            )
        }
    }

    // MARK: Region mode

    private var currentRegionName: String {
        guard let region = settings.location?.region else { return tr("locationNone") }
        let name = LocationCatalog.regionName(region, locale: settings.locale)
        return name.isEmpty ? tr("locationNone") : name
    }

    /// Mirrors `initialLocation` in settings.ts: drop values that don't fit the current picker mode.
    private func sanitizeStoredLocation() {
        let stored = settings.location
        let sanitized = LocationCatalog.sanitize(stored)
        if sanitized != stored {
            settings.location = sanitized
        }
    }
}

/// Searchable country/region list; selecting a row stores `{ region }` and pops back.
private struct RegionPickerList: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appContainer) private var container
    @State private var query = ""

    private var settings: AppSettings { container.settings }

    var body: some View {
        let locale = settings.locale
        let selected = settings.location?.region
        let regions = filtered(LocationCatalog.sortedRegions(locale: locale))

        List {
            if query.isEmpty {
                row(title: tr("locationNone"), isSelected: selected == nil) {
                    settings.location = nil
                }
            }
            ForEach(regions, id: \.code) { region in
                row(title: region.name, isSelected: region.code == selected) {
                    settings.location = LocationCatalog.normalize(UserLocation(region: region.code))
                }
            }
        }
        .overlay {
            if regions.isEmpty && !query.isEmpty {
                ContentUnavailableView(tr("locationNoResults"), systemImage: "magnifyingglass")
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: Text(tr("locationSearchPrompt")))
        .navigationTitle(tr("locationRegionLabel"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func filtered(_ regions: [(code: String, name: String)]) -> [(code: String, name: String)] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return regions }
        return regions.filter {
            $0.name.localizedStandardContains(text) || $0.code.caseInsensitiveCompare(text) == .orderedSame
        }
    }

    private func row(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            action()
            dismiss()
        } label: {
            HStack {
                Text(title)
                    .foregroundStyle(Color.primary)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
