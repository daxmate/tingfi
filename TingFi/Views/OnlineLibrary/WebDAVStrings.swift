//
//  WebDAVStrings.swift
//  TingFi
//
//  网络曲库 T1 一期 · 文案入口（2026-12-11）。
//
//  为什么集中：WebDAV 设置页 / 浏览器 / 错误分类共用同一批 key；散在视图里
//  容易漏 8 语言同步（契约测试会扫 key 集合）。这里只做 `key -> .localized` 转发，
//  不复制文案、不做条件分支。
//

import Foundation

enum WebDAVStrings {
    // 设置页
    static var title: String { "webdav_title".localized }
    static var settingsFooter: String { "webdav_settings_footer".localized }
    static var serversSection: String { "webdav_servers_section".localized }
    static var serversEmpty: String { "webdav_servers_empty".localized }
    static var addServer: String { "webdav_add_server".localized }
    static var editServer: String { "webdav_edit_server".localized }
    static var serverName: String { "webdav_server_name".localized }
    static var serverURL: String { "webdav_server_url".localized }
    static var username: String { "webdav_username".localized }
    static var password: String { "webdav_password".localized }
    static var passwordHint: String { "webdav_password_hint".localized }
    static var allowInsecureHTTP: String { "webdav_allow_insecure_http".localized }
    static var allowInsecureHTTPFooter: String { "webdav_allow_insecure_http_footer".localized }
    static var trustSelfSignedCertificate: String { "webdav_trust_self_signed".localized }
    static var trustSelfSignedCertificateFooter: String { "webdav_trust_self_signed_footer".localized }
    static var testConnection: String { "webdav_test_connection".localized }
    static var testing: String { "webdav_testing".localized }
    static var testSuccess: String { "webdav_test_success".localized }
    static var testFailed: String { "webdav_test_failed".localized }

    // 入库根目录
    static var libraryRoot: String { "webdav_library_root".localized }
    static var libraryRootFooter: String { "webdav_library_root_footer".localized }
    static var libraryRootSet: String { "webdav_library_root_set".localized }
    static var libraryRootClear: String { "webdav_library_root_clear".localized }
    static var libraryRootStatusOn: String { "webdav_library_root_status_on".localized }
    static var libraryRootStatusOff: String { "webdav_library_root_status_off".localized }
    static var libraryRefresh: String { "webdav_library_refresh".localized }
    static var libraryIndexing: String { "webdav_library_indexing".localized }
    static var sourceBadge: String { "webdav_source_badge".localized }
    static var librarySummary: String { "webdav_library_summary".localized }

    static func libraryRootStatusOn(path: String) -> String {
        String(format: libraryRootStatusOn, path)
    }

    static func librarySummary(inserted: Int, updated: Int, deleted: Int) -> String {
        String(format: librarySummary, inserted, updated, deleted)
    }

    // 地址填写说明
    static var addressHelpTitle: String { "webdav_address_help_title".localized }
    static var addressHelpIntro: String { "webdav_address_help_intro".localized }
    static var addressHelpPorts: String { "webdav_address_help_ports".localized }
    static var addressHelpPath: String { "webdav_address_help_path".localized }
    static var addressHelpTransport: String { "webdav_address_help_transport".localized }
    static var addressHelpNAS: String { "webdav_address_help_nas".localized }
    static var addressHelpSelfTest: String { "webdav_address_help_selftest".localized }
    static var addressHelpClose: String { "webdav_address_help_close".localized }

    // 缓存
    static var cacheSection: String { "webdav_cache_section".localized }
    static var cacheLimit: String { "webdav_cache_limit".localized }
    static var offlineRetain: String { "webdav_offline_retain".localized }
    static var offlineRetainFooter: String { "webdav_offline_retain_footer".localized }
    static var cacheUsage: String { "webdav_cache_usage".localized }
    static var clearCache: String { "webdav_clear_cache".localized }
    static var clearCacheConfirm: String { "webdav_clear_cache_confirm".localized }
    static var clearCacheDone: String { "webdav_cache_cleared".localized }

    // 浏览器
    static var browse: String { "webdav_browse".localized }
    static var browserTitle: String { "webdav_browser_title".localized }
    static var up: String { "webdav_up".localized }
    static var reload: String { "webdav_reload".localized }
    static var emptyFolder: String { "webdav_empty_folder".localized }
    static var downloading: String { "webdav_downloading".localized }
    static var cancelDownload: String { "webdav_cancel_download".localized }
    static var deleteServerConfirm: String { "webdav_delete_server_confirm".localized }
    static var serverMissing: String { "webdav_server_missing".localized }

    // 刮削写回
    static var scrapeMenu: String { "webdav_scrape_menu".localized }
    static var scrapeTitle: String { "webdav_scrape_title".localized }
    static var scrapePickTitle: String { "webdav_scrape_pick_title".localized }
    static var scrapeWriting: String { "webdav_scrape_writing".localized }
    static var scrapeDone: String { "webdav_scrape_done".localized }
    static var scrapeFailed: String { "webdav_scrape_failed".localized }
    static var scrapeErrorConflict: String { "webdav_scrape_error_conflict".localized }
    static var scrapeSearching: String { "tag_editor_scraping".localized }
    static var scrapeNoCandidates: String { "tag_editor_no_candidates".localized }
    static var scrapeBatch: String { "context_batch_scrape".localized }
    static var scrapeBatchSummary: String { "batch_summary".localized }

    static func scrapeBatchSummary(written: Int, skipped: Int, failed: Int) -> String {
        String(format: scrapeBatchSummary, written, skipped, failed)
    }

    // 浏览页列表体验：工具条 / 筛选 / 排序 / 视图 / 右键提示
    static var filterNameTitle: String { "webdav_filter_name_title".localized }
    static var filterNamePlaceholder: String { "webdav_filter_name_placeholder".localized }
    static var filterTypeTitle: String { "webdav_filter_type_title".localized }
    static var filterTypeAll: String { "webdav_filter_type_all".localized }
    static var filterTypeAudio: String { "webdav_filter_type_audio".localized }
    static var filterTypeDirectory: String { "webdav_filter_type_directory".localized }
    static var filterTypeOther: String { "webdav_filter_type_other".localized }
    static var filterApply: String { "webdav_filter_apply".localized }
    static var filterResultCount: String { "webdav_filter_result_count".localized }
    static var filterEmptyTitle: String { "webdav_filter_empty_title".localized }
    static var sortName: String { "webdav_sort_name".localized }
    static var sortSize: String { "webdav_sort_size".localized }
    static var sortModified: String { "webdav_sort_modified".localized }
    static var sortType: String { "webdav_sort_type".localized }
    static var viewList: String { "webdav_view_list".localized }
    static var viewGrid: String { "webdav_view_grid".localized }
    static var libraryMenuHint: String { "webdav_library_menu_hint".localized }
    static var playMenu: String { "play".localized }
    static var playNextMenu: String { "play_next".localized }
    static var favoriteMenu: String { "add_to_liked_songs".localized }
    static var addToPlaylistMenu: String { "add_to_playlist".localized }

    static func filterResultCountText(count: Int) -> String {
        String(format: filterResultCount, count)
    }

    // 通用
    static var save: String { "webdav_save".localized }
    static var cancel: String { "webdav_cancel".localized }
    static var delete: String { "webdav_delete".localized }
    static var edit: String { "webdav_edit".localized }

    // 校验 / 错误
    static var errorEmptyName: String { "webdav_error_empty_name".localized }
    static var errorInvalidURL: String { "webdav_error_invalid_url".localized }
    static var errorInsecureHTTP: String { "webdav_error_insecure_http".localized }
    static var errorInvalidLibraryRoot: String { "webdav_error_invalid_library_root".localized }
    static var musicRoot: String { "webdav_music_root".localized }
    static var musicRootFooter: String { "webdav_music_root_footer".localized }
    static var errorInvalidRoot: String { "webdav_error_invalid_root_path".localized }
    static var errorCertificateUntrusted: String { "webdav_error_certificate_untrusted".localized }

    static func message(for key: String) -> String {
        key.localized
    }
}
