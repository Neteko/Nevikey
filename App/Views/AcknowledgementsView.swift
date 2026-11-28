import SwiftUI

/// Credits for the code and data Nevikey is built from (menu: Ghi nhận…).
struct AcknowledgementsView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                section("Mã nguồn", "Nevikey dùng mã nguồn của:", Acknowledgements.code)
                section("Dữ liệu từ ngữ", "Nevikey tự chuyển Anh/Việt nhờ thống kê từ ngữ đếm từ các nguồn này. Trong ứng dụng chỉ có số liệu thống kê, không có văn bản nào.", Acknowledgements.wordData)
                section("Dữ liệu kiểm thử", "Chỉ dùng để đo và cải thiện độ chính xác, không có trong ứng dụng.", Acknowledgements.testData)
            }
            .padding(24)
        }
        .frame(width: 520)
        .frame(minHeight: 300, maxHeight: 600)
    }

    private func section(_ title: String, _ note: String, _ items: [Credit]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(items) { c in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 1) {
                        if !c.url.isEmpty, let url = URL(string: c.url) {
                            Link(c.name, destination: url)
                        } else {
                            Text(c.name)
                        }
                        Text(c.by).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(c.license).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
