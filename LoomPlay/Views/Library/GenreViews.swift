import SwiftUI

struct GenreLink: Hashable { let id: Genre.ID }

struct GenreRow: View {
  let genre: Genre

  var body: some View {
    HStack {
      Text(genre.title).font(.headline)
      Spacer()
      Text(genre.songs.count == 1 ? "1 song" : "\(genre.songs.count) songs").font(.subheadline)
        .foregroundStyle(.secondary)
    }.frame(minHeight: 44).accessibilityElement(children: .combine)
  }
}
