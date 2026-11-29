import SwiftUI
import UIKit

enum AppIdentity {
    static let name = "熊猫阅读"
    static let authorURL = URL(string: "https://github.com/Aminark")!
    static let projectURL = URL(string: "https://github.com/Aminark/legado-ios")!
}

struct AboutView: View {
    private var name: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? AppIdentity.name }
    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—" }
    private var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—" }
    private var diagnosticSummary: String {
        "\(name) \(version) (\(build))\niOS \(UIDevice.current.systemVersion)\n数据库版本 \(LegadoDatabase.schemaVersion)"
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 12) {
                    Image("BrandIcon").resizable().scaledToFit()
                        .frame(width: 80, height: 80)
                        .clipShape(RoundedRectangle(cornerRadius: 18))
                    Text(name).font(.title2.weight(.semibold))
                    Text("本地阅读，自由管理").font(.subheadline).foregroundStyle(.secondary)
                    Text("支持 TXT / EPUB 的 iOS 阅读应用")
                        .font(.footnote).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity).padding(.vertical, 16)
                ReadingLabeledContent("版本", value: version)
                ReadingLabeledContent("构建", value: build)
                ReadingLabeledContent("系统", value: "iOS \(UIDevice.current.systemVersion)")
                ReadingShareLink(item: diagnosticSummary) { Label("分享版本信息", systemImage: "square.and.arrow.up") }
            }
            Section {
                Link(destination: AppIdentity.authorURL) {
                    Label("开发者 · Aminark", systemImage: "person.crop.circle")
                }
                Link(destination: AppIdentity.projectURL) {
                    Label("项目源码 · legado-ios", systemImage: "chevron.left.forwardslash.chevron.right")
                }
                ReadingShareLink(item: AppIdentity.projectURL) {
                    Label("分享项目地址", systemImage: "square.and.arrow.up")
                }
                ReadingLabeledContent("许可证", value: "GPL-3.0")
                ReadingLabeledContent("安装方式", value: "IPA 自行签名")
            } header: {
                Text("项目与开发者")
            } footer: {
                Text("IPA 可从项目 GitHub Releases 获取，并自行签名安装。")
            }
            Section("开源许可") {
                NavigationLink("开源许可") { OpenSourceLicensesView() }
            }
            Section("免责协议") {
                Text("熊猫阅读不提供在线书库。用户导入的 TXT / EPUB 文件及浏览器访问的内容由相应权利人提供，版权归原作者所有。")
                Text("用户应对导入文件、浏览器访问及油猴脚本的使用行为负责，遵守适用法律法规和网站规则，不得侵犯他人权益或未经授权复制、分发作品。")
                Text("如发现涉嫌侵权内容，请停止访问并删除相关本地文件。本协议不免除任何一方依法应承担的责任。")
            }
            .font(.footnote)
            .lineSpacing(4)
            .textSelection(.enabled)
            Section("数据与隐私") {
                Text("书架、阅读进度、净化规则和诊断日志保存在本机。使用浏览器或油猴脚本时，会连接你访问的网站。")
                Text("应用不会自动上传诊断日志；可在日志页面手动导出。")
                Text("应用不提供在线书库。请仅导入和访问你有权使用的内容。")
            }.font(.footnote)
        }
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct OpenSourceLicensesView: View {
    var body: some View {
        List {
            license("熊猫阅读 / Legado", resource: "Legado-LICENSE", detail: "GNU GPL v3")
            license("SwiftSoup", resource: "SwiftSoup-LICENSE", detail: "MIT License")
            license("Kanna", resource: "Kanna-LICENSE", detail: "MIT License")
            license("Readium 及其依赖", resource: "Readium-LICENSE", detail: "组件、依赖与字体许可证")
            license("ZIPFoundation", resource: "ZIPFoundation-LICENSE", detail: "MIT License")
        }.navigationTitle("开源许可").navigationBarTitleDisplayMode(.inline)
    }

    private func license(_ title: String, resource: String, detail: String) -> some View {
        NavigationLink {
            ScrollView {
                Text((Bundle.main.url(forResource: resource, withExtension: "txt")
                    .flatMap { try? String(contentsOf: $0, encoding: .utf8) }) ?? "许可文件无法读取")
                    .font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding()
            }.navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        } label: { ReadingLabeledContent(title, value: detail) }
    }
}
