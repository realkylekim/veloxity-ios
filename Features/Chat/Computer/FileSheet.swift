import QuickLook
import UIKit

/// Opens a file that a computer handed over.
final class FileSheet:NSObject,QLPreviewControllerDataSource {
    private final class Item:NSObject,QLPreviewItem { let previewItemURL:URL?, previewItemTitle:String?; init(_ file:URL,_ name:String?) { previewItemURL = file; previewItemTitle = name } }
    private let item:Item
    private init(_ file:URL,_ name:String?) { item = Item(file,name) }
    private static var open:FileSheet?
    static func show(_ file:URL,name:String? = nil,from view:UIView?) {
        guard var top = (view?.window ?? UIApplication.shared.homeWindow)?.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        let sheet = FileSheet(file,name), page = QLPreviewController()
        open = sheet
        page.dataSource = sheet
        top.present(page,animated:true)
    }
    func numberOfPreviewItems(in controller:QLPreviewController) -> Int { 1 }
    func previewController(_ controller:QLPreviewController,previewItemAt index:Int) -> any QLPreviewItem { item }
}
