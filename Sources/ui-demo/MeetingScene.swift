import AppKit
import SwiftUI

/// A screen with a video call in no particular app, and Baruch's strip at its right edge. The people are drawn, nobody real.
struct MeetingScene: View {
    enum Moment { case talking, ended }
    static let size = CGSize(width: 1120, height: 740)
    static let strip = CGSize(width: 360, height: 716)

    let baruch: NSImage
    let moment: Moment
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 12) {
            meeting.clipShape(.rect(cornerRadius: 14)).shadow(color: .black.opacity(0.35), radius: 10, y: 4)
            Image(nsImage: baruch).resizable().frame(width: Self.strip.width, height: Self.strip.height)
                .clipShape(.rect(cornerRadius: 14)).shadow(color: .black.opacity(0.35), radius: 10, y: 4)
        }
        .padding(12)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(LinearGradient(colors: scheme == .dark ? [Color(hex: 0x12303A), Color(hex: 0x1B1E3C)] : [Color(hex: 0x8FD3CB), Color(hex: 0x9DB4E8)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
    }

    private var meeting: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                ForEach([0xFF5F57, 0xFEBC2E, 0x28C840], id: \.self) { Circle().fill(Color(hex: $0)).frame(width: 12, height: 12) }
                Spacer()
                Text(moment == .talking ? "Renewal · 3 people" : "Renewal").font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.75))
                Spacer()
                Color.clear.frame(width: 52, height: 12)
            }
            switch moment {
            case .talking:
                Tile(person: .maya, isSpeaking: true)
                HStack(spacing: 12) {
                    Tile(person: .tom)
                    Tile(person: .dana)
                }
                .frame(height: 190)
                controls
            case .ended: ended
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(hex: 0x1C1D22))
    }

    private var controls: some View {
        HStack(spacing: 14) {
            ForEach(["mic.fill", "video.fill", "rectangle.on.rectangle", "bubble.left.fill", "person.2.fill"], id: \.self) { symbol in
                Image(systemName: symbol).font(.system(size: 16)).frame(width: 44, height: 44).background(.white.opacity(0.12), in: .circle)
            }
            Image(systemName: "phone.down.fill").font(.system(size: 16)).frame(width: 64, height: 44).background(Color(hex: 0xE5484D), in: .capsule)
        }
        .foregroundStyle(.white)
    }

    private var ended: some View {
        VStack(spacing: 22) {
            Spacer()
            HStack(spacing: -14) {
                ForEach(Person.all, id: \.name) { person in
                    Portrait(person: person).frame(width: 88, height: 88).background(person.wall).clipShape(.circle)
                        .padding(4).background(Color(hex: 0x1C1D22), in: .circle)
                }
            }
            VStack(spacing: 6) {
                Text("The meeting has ended").font(.system(size: 24, weight: .semibold)).foregroundStyle(.white)
                Text("Renewal · 22 minutes").font(.system(size: 14)).foregroundStyle(.white.opacity(0.6))
            }
            Text("Back to home").font(.system(size: 14, weight: .medium)).foregroundStyle(.white)
                .padding(.horizontal, 20).padding(.vertical, 10).background(.white.opacity(0.14), in: .capsule)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct Person {
    let name: String
    let skin, hair, shirt, wall: Color
    var hasLongHair = false

    static let maya = Person(name: "Maya", skin: Color(hex: 0xC98F68), hair: Color(hex: 0x2B1D18), shirt: Color(hex: 0xE2A336), wall: Color(hex: 0x3F6F73), hasLongHair: true)
    static let tom = Person(name: "Tom", skin: Color(hex: 0xF0C5A2), hair: Color(hex: 0x8A5A33), shirt: Color(hex: 0x3D5A80), wall: Color(hex: 0x7D6B8A))
    static let dana = Person(name: "Dana (you)", skin: Color(hex: 0xE3AF88), hair: Color(hex: 0x5B2E20), shirt: Color(hex: 0x5E8C61), wall: Color(hex: 0x5F6F8F), hasLongHair: true)
    static let all = [maya, tom, dana]
}

private struct Tile: View {
    let person: Person
    var isSpeaking = false

    var body: some View {
        Portrait(person: person)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(LinearGradient(colors: [person.wall, person.wall.opacity(0.7)], startPoint: .top, endPoint: .bottom))
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 6) {
                    if isSpeaking { Image(systemName: "waveform") }
                    Text(person.name)
                }
                .font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
                .padding(.horizontal, 10).padding(.vertical, 5).background(.black.opacity(0.5), in: .rect(cornerRadius: 7)).padding(10)
            }
            .clipShape(.rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(isSpeaking ? Color(hex: 0x4ADE80) : .clear, lineWidth: 3))
    }
}

/// Head and shoulders, cut off by the bottom edge.
private struct Portrait: View {
    let person: Person

    var body: some View {
        GeometryReader { space in
            let unit = space.size.height / 100, middle = space.size.width / 2
            ZStack {
                if person.hasLongHair {
                    UnevenRoundedRectangle(topLeadingRadius: 23 * unit, bottomLeadingRadius: 9 * unit, bottomTrailingRadius: 9 * unit, topTrailingRadius: 23 * unit)
                        .fill(person.hair).frame(width: 46 * unit, height: 62 * unit).position(x: middle, y: 47 * unit)
                }
                Ellipse().fill(person.shirt).frame(width: 86 * unit, height: 76 * unit).position(x: middle, y: 111 * unit)
                RoundedRectangle(cornerRadius: 6 * unit).fill(person.skin).brightness(-0.07).frame(width: 14 * unit, height: 22 * unit).position(x: middle, y: 67 * unit)
                Ellipse().fill(person.skin).frame(width: 33 * unit, height: 41 * unit).position(x: middle, y: 44 * unit)
                // The hair in front: the top of the head, above the forehead.
                Ellipse().fill(person.hair).frame(width: 38 * unit, height: 44 * unit).position(x: middle, y: 40 * unit)
                    .mask(alignment: .top) { Rectangle().frame(height: 31 * unit) }
                HStack(spacing: 10 * unit) { ForEach(0..<2, id: \.self) { _ in Circle().fill(Color(hex: 0x2A2320)).frame(width: 3 * unit, height: 3 * unit) } }
                    .position(x: middle, y: 44 * unit)
                Circle().trim(from: 0.08, to: 0.42).stroke(Color(hex: 0x8C3F36), style: .init(lineWidth: 1.5 * unit, lineCap: .round))
                    .frame(width: 12 * unit, height: 12 * unit).position(x: middle, y: 49 * unit)
            }
        }
    }
}

private extension Color {
    init(hex: Int) { self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255) }
}
