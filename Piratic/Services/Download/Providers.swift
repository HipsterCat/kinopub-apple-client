import Foundation
import PiraticKit
import KinoPubBackend

protocol DownloadedFilesDatabaseProvider {
  var downloadedFilesDatabase: DownloadedFilesDatabase<DownloadMeta> { get set }
}

protocol DownloadManagerProvider {
  var downloadManager: DownloadManager<DownloadMeta> { get set }
}

protocol FileSaverProvider {
  var fileSaver: FileSaving { get set }
}
