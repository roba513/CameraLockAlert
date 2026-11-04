import SwiftUI
import MapKit

struct PlacesSection: View {
    @EnvironmentObject var m: LocationMonitor
    @State private var editing: Place?
    var body: some View {
        Section {
            ForEach(m.places) { p in
                Button { editing = p } label: {
                    HStack(spacing: 12) {
                        ZStack(alignment: .bottomTrailing) {
                            Image(systemName: "mappin.circle.fill")
                                .font(.system(size: 28)).foregroundStyle(.white, Color.accentColor.opacity(0.85))
                            if m.currentPlaceName == p.name {
                                Circle().fill(.green).frame(width: 10, height: 10)
                                    .overlay(Circle().stroke(Color(.secondarySystemGroupedBackground), lineWidth: 2))
                            }
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name).font(.headline).foregroundStyle(.white)
                            Text(String(format: "%.5f, %.5f · 반경 %dm · 근처 +%dm", p.latitude, p.longitude, Int(p.radius), Int(p.near)))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if m.currentPlaceName == p.name { Text("안").font(.caption.bold()).foregroundStyle(.green) }
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button(role: .destructive) { m.delete(id: p.id) } label: { Label("삭제", systemImage: "trash") }
                }
            }
            .onDelete { m.delete(at: $0) }
            if m.places.count < LocationMonitor.maxPlaces {
                Button {
                    let c = m.currentCoordinate() ?? m.places.first?.coordinate
                        ?? .init(latitude: LocationMonitor.defaultLat, longitude: LocationMonitor.defaultLon)
                    editing = Place(name: "장소 \(m.places.count + 1)", latitude: c.latitude, longitude: c.longitude, radius: 200)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "plus.circle.fill").font(.system(size: 22)).foregroundStyle(Color.accentColor)
                        Text("장소 추가 (지도에서 선택)").foregroundStyle(.white)
                    }
                }
            }
        } header: { Text("감시 장소 (\(m.places.count)/\(LocationMonitor.maxPlaces))") }
          footer: { Text("장소를 눌러 지도에서 고치고, 왼쪽으로 밀어 삭제해요. 첫 장소도 지울 수 있어요.") }
        .sheet(item: $editing) { p in PlaceEditor(place: p).environmentObject(m) }
    }
}

struct PlaceEditor: View {
    @EnvironmentObject var m: LocationMonitor
    @Environment(\.dismiss) private var dismiss
    @State var place: Place
    @State private var camera: MapCameraPosition = .automatic
    @State private var query = ""
    @State private var results: [MKMapItem] = []
    @State private var searching = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    TextField("주소·장소 검색", text: $query).textFieldStyle(.roundedBorder)
                        .submitLabel(.search).onSubmit(search)
                    Button("검색", action: search).disabled(query.isEmpty)
                }.padding(8)
                if !results.isEmpty {
                    List(results, id: \.self) { item in
                        Button {
                            let c = item.placemark.coordinate
                            place.latitude = c.latitude; place.longitude = c.longitude
                            if place.name.hasPrefix("장소 "), let n = item.name { place.name = n }
                            results = []; recenter()
                        } label: {
                            VStack(alignment: .leading) {
                                Text(item.name ?? "-")
                                Text(item.placemark.title ?? "").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }.frame(maxHeight: 200).listStyle(.plain)
                }
                MapReader { proxy in
                    Map(position: $camera) {
                        Annotation(place.name, coordinate: place.coordinate) {
                            Image(systemName: "mappin.circle.fill").font(.title).foregroundStyle(.red)
                        }
                        MapCircle(center: place.coordinate, radius: place.outerRadius)
                            .foregroundStyle(.orange.opacity(0.08)).stroke(.orange, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        MapCircle(center: place.coordinate, radius: place.radius)
                            .foregroundStyle(.red.opacity(0.15)).stroke(.red, lineWidth: 2)
                        UserAnnotation()
                    }
                    .onTapGesture { pt in
                        if let c = proxy.convert(pt, from: .local) { place.latitude = c.latitude; place.longitude = c.longitude }
                    }
                }
                Form {
                    TextField("이름", text: $place.name)
                    VStack(alignment: .leading) {
                        Text("반경 \(Int(place.radius))m")
                        Slider(value: $place.radius, in: 100...1000, step: 50)
                    }
                    VStack(alignment: .leading) {
                        Text("근처 범위 +\(Int(place.near))m (주황 점선)")
                        Slider(value: $place.near, in: 200...3000, step: 100)
                    }
                    Text(String(format: "%.5f, %.5f", place.latitude, place.longitude)).font(.caption).foregroundStyle(.secondary)
                    Button("현재 위치로 설정") {
                        if let c = m.currentCoordinate() { place.latitude = c.latitude; place.longitude = c.longitude; recenter() }
                        else { m.setPlaceToCurrentLocation(id: place.id); dismiss() }
                    }
                    if m.place(id: place.id) != nil {
                        Button("이 장소 삭제", role: .destructive) { m.delete(id: place.id); dismiss() }
                    }
                }.frame(height: 290)
            }
            .navigationTitle("장소 설정").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("저장") { if place.name.trimmingCharacters(in: .whitespaces).isEmpty { place.name = "장소" }; m.upsert(place); dismiss() }
                }
            }
            .onAppear(perform: recenter)
        }
    }

    private func recenter() {
        camera = .region(MKCoordinateRegion(center: place.coordinate, latitudinalMeters: place.outerRadius * 2.6, longitudinalMeters: place.outerRadius * 2.6))
    }
    private func search() {
        let r = MKLocalSearch.Request(); r.naturalLanguageQuery = query
        r.region = MKCoordinateRegion(center: place.coordinate, latitudinalMeters: 50000, longitudinalMeters: 50000)
        MKLocalSearch(request: r).start { resp, _ in results = resp?.mapItems ?? [] }
    }
}
