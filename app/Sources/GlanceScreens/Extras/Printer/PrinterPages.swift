import Foundation
import GlanceCore

extension ExtrasServices {
    /// The printers the printer page shows. The engine replaces this with
    /// its live connections before building pages.
    public static var printers: PrinterSource = NoPrinters()
}

extension ScreenCatalog {
    static let printerScreens: [ScreenFactory] = [
        ScreenFactory("printer", name: "Printer", summary: "A Bambu Lab printer on your network: progress, time left, temperatures, filament, errors") { _ in
            PrinterScreen(source: ExtrasServices.printers)
        },
    ]
}

extension ScreensGallery {
    static let printerGallery: [Gallery.Entry] = {
        typealias S = SamplePrinterSource
        func page(_ list: PrinterStatus...) -> Screen { PrinterScreen(source: S(list)) }
        return [
            Gallery.Entry("printer", "Printer, printing: two material units, eight slots") { page(S.printer(.printing)) },
            Gallery.Entry("printer-prepare", "Printer, getting ready: heating towards the targets") { page(S.printer(.preparing, units: 1)) },
            Gallery.Entry("printer-paused", "Printer, paused because the filament ran out") { page(S.printer(.paused, units: 1)) },
            Gallery.Entry("printer-done", "Printer, finished 18 minutes ago") { page(S.printer(.finished, units: 1)) },
            Gallery.Entry("printer-failed", "Printer, failed with a health code") { page(S.printer(.failed)) },
            Gallery.Entry("printer-stopped", "Printer, stopped by the user") { page(S.printer(.cancelled, units: 1)) },
            Gallery.Entry("printer-idle", "Printer, ready, with the last job") { page(S.printer(.idle, units: 1)) },
            Gallery.Entry("printer-no-ams", "Printer, printing from the spool holder (no material unit)") {
                page(S.printer(.printing, name: "A1 mini", units: 0) {
                    $0.chamber = nil
                    $0.secondsLeft = 23 * 60
                    $0.progress = 0.83
                    $0.layer = 96
                    $0.totalLayers = 115
                    $0.file = "Benchy"
                })
            },
            Gallery.Entry("printer-long", "Printer, a long job that ends another day, changing filament") {
                page(S.printer(.printing) {
                    $0.secondsLeft = (26 * 60 + 5) * 60
                    $0.progress = 0.07
                    $0.layer = 61
                    $0.totalLayers = 1840
                    $0.stage = "Changing filament"
                    $0.file = "Articulated dragon, large, four colours (plate 2)"
                    $0.nozzles = [.init(248, target: 255)]
                    $0.bed = .init(80, target: 80)
                    $0.chamber = .init(46)
                })
            },
            Gallery.Entry("printer-offline", "Printer that does not answer, with when it was last heard") {
                page(S.printer(.printing, link: .offline(.unreachable), units: 1) { $0.updatedAt = S.now.addingTimeInterval(-(2 * 3600 + 14 * 60)) })
            },
            Gallery.Entry("printer-unreachable", "Printer that has not answered since Glance started") {
                page(S.printer(.unknown, link: .offline(.unreachable), units: 1) { $0.updatedAt = nil })
            },
            Gallery.Entry("printer-code", "Printer that refused the access code") {
                page(S.printer(.unknown, link: .offline(.accessDenied), units: 1) { $0.updatedAt = nil })
            },
            Gallery.Entry("printer-untrusted", "Printer whose certificate is not the one remembered at setup") {
                page(S.printer(.unknown, link: .offline(.certificateChanged), units: 1) { $0.updatedAt = nil })
            },
            Gallery.Entry("printer-silent", "Printer that is connected but sends no reports") {
                page(S.printer(.unknown, link: .silent, units: 1) { $0.updatedAt = nil })
            },
            Gallery.Entry("printer-connecting", "Printer, first connection being made") {
                page(S.printer(.unknown, link: .connecting, units: 1) { $0.updatedAt = nil })
            },
            Gallery.Entry("printer-two", "Two printers: the one printing is shown, the other is a chip in the header") {
                page(S.printer(.idle, name: "P1S", units: 1), S.printer(.printing, name: "X1C"))
            },
            Gallery.Entry("printer-farm", "Four printers: chips for the three not shown") {
                page(
                    S.printer(.printing, name: "X1C"), S.printer(.paused, name: "P1S", units: 1),
                    S.printer(.finished, name: "A1", units: 1), S.printer(.printing, name: "H2D", link: .offline(.unreachable))
                )
            },
            Gallery.Entry("printer-sixteen", "Printer with four material units: sixteen slots") {
                page(S.printer(.printing, units: 4))
            },
            Gallery.Entry("printer-none", "Printer page with no printer set up") { PrinterScreen(source: NoPrinters()) },
        ]
    }()
}
