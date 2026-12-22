//
//  SMBStrings.swift
//  TingFi
//
//  网络曲库 SMB 批次 SMB-1 · 文案入口（2026-12-22）。
//
//  与 WebDAVStrings 同口径：只做 key -> .localized 转发，不复制文案；
//  新增 key 必须 8 个 lproj 同步（SMBSettingsTests 的本地化覆盖测试锁 key 集合）。
//

import Foundation

enum SMBStrings {
    // 设置页
    static var title: String { "smb_title".localized }
    static var settingsFooter: String { "smb_settings_footer".localized }
    static var serversSection: String { "smb_servers_section".localized }
    static var serversEmpty: String { "smb_servers_empty".localized }
    static var addServer: String { "smb_add_server".localized }
    static var editServer: String { "smb_edit_server".localized }
    static var deleteServerConfirm: String { "smb_delete_server_confirm".localized }

    // 表单字段
    static var displayName: String { "smb_display_name".localized }
    static var host: String { "smb_host".localized }
    static var port: String { "smb_port".localized }
    static var share: String { "smb_share".localized }
    static var username: String { "smb_username".localized }
    static var password: String { "smb_password".localized }
    static var passwordHint: String { "smb_password_hint".localized }
    static var passwordKeepPlaceholder: String { "smb_password_keep_placeholder".localized }
    static var domain: String { "smb_domain".localized }
    static var guest: String { "smb_guest".localized }
    static var guestFooter: String { "smb_guest_footer".localized }
    static var requiresEncryption: String { "smb_requires_encryption".localized }
    static var requiresEncryptionFooter: String { "smb_requires_encryption_footer".localized }
    static var musicDirectory: String { "smb_music_directory".localized }
    static var musicDirectoryFooter: String { "smb_music_directory_footer".localized }
    static var chooseDirectory: String { "smb_choose_directory".localized }
    static var directoryPickerTitle: String { "smb_directory_picker_title".localized }

    // 地址解析
    static var addressSection: String { "smb_address_section".localized }
    static var addressInput: String { "smb_address_input".localized }
    static var addressParse: String { "smb_address_parse".localized }
    static var addressHint: String { "smb_address_hint".localized }

    // 共享枚举
    static var listShares: String { "smb_list_shares".localized }
    static var listingShares: String { "smb_listing_shares".localized }
    static var sharesSection: String { "smb_shares_section".localized }
    static var sharesEmpty: String { "smb_shares_empty".localized }

    // 浏览页（SMB-2）
    static var browse: String { "smb_browse".localized }
    static var refresh: String { "smb_refresh".localized }
    static var up: String { "smb_up".localized }
    static var emptyFolder: String { "smb_empty_folder".localized }
    static var cancelDownload: String { "smb_cancel_download".localized }

    // 浏览页列表体验（SMB-3）：工具条 / 筛选 / 排序 / 视图 / 菜单
    static var filterNameTitle: String { "smb_filter_name_title".localized }
    static var filterNamePlaceholder: String { "smb_filter_name_placeholder".localized }
    static var filterTypeTitle: String { "smb_filter_type_title".localized }
    static var filterTypeAll: String { "smb_filter_type_all".localized }
    static var filterTypeAudio: String { "smb_filter_type_audio".localized }
    static var filterTypeDirectory: String { "smb_filter_type_directory".localized }
    static var filterTypeOther: String { "smb_filter_type_other".localized }
    static var filterApply: String { "smb_filter_apply".localized }
    static var filterResultCount: String { "smb_filter_result_count".localized }
    static var filterEmptyTitle: String { "smb_filter_empty_title".localized }
    static var sortName: String { "smb_sort_name".localized }
    static var sortSize: String { "smb_sort_size".localized }
    static var sortModified: String { "smb_sort_modified".localized }
    static var sortType: String { "smb_sort_type".localized }
    static var viewList: String { "smb_view_list".localized }
    static var viewGrid: String { "smb_view_grid".localized }
    static var openMenu: String { "smb_open_menu".localized }

    // 复用既有通用文案（8 语言齐全，不另起第二份文案）
    static var filterMenu: String { "filter".localized }
    static var sortMenu: String { "sort".localized }
    static var filterClear: String { "filter_clear".localized }
    static var sortAscending: String { "sort_ascending".localized }
    static var sortDescending: String { "sort_descending".localized }
    static var locatePlayingTrack: String { "locate_playing_track".localized }
    static var playMenu: String { "play".localized }
    static var playNextMenu: String { "play_next".localized }

    static func filterResultCountText(count: Int) -> String {
        String(format: filterResultCount, count)
    }

    // 通用
    static var save: String { "smb_save".localized }
    static var cancel: String { "smb_cancel".localized }
    static var delete: String { "smb_delete".localized }
    static var edit: String { "smb_edit".localized }

    static func validationMessage(for error: SMBSettingsError) -> String {
        switch error {
        case .emptyDisplayName: return "smb_error_empty_display_name".localized
        case .emptyHost: return "smb_error_empty_host".localized
        case .invalidHost: return "smb_error_invalid_host".localized
        case .invalidPort: return "smb_error_invalid_port".localized
        case .emptyShare: return "smb_error_empty_share".localized
        case .invalidShare: return "smb_error_invalid_share".localized
        case .emptyUsername: return "smb_error_empty_username".localized
        case .invalidRootPath: return "smb_error_invalid_root_path".localized
        }
    }

    static func message(for error: SMBError) -> String {
        switch error {
        case .invalidAddress: return "smb_error_invalid_address".localized
        case .invalidArgument: return "smb_error_invalid_argument".localized
        case .missingShare: return "smb_error_missing_share".localized
        case .authenticationFailed: return "smb_error_authentication_failed".localized
        case .accessDenied: return "smb_error_access_denied".localized
        case .shareNotFound: return "smb_error_share_not_found".localized
        case .notFound: return "smb_error_not_found".localized
        case .timeout: return "smb_error_timeout".localized
        case .cancelled: return "smb_error_cancelled".localized
        case .connectionFailed: return "smb_error_connection_failed".localized
        case .notConnected: return "smb_error_not_connected".localized
        case .notSupported: return "smb_error_not_supported".localized
        case .ioFailure: return "smb_error_io_failure".localized
        case .unknown: return "smb_error_generic".localized
        }
    }

    static func message(for error: SMBAddressError) -> String {
        switch error {
        case .emptyHost: return "smb_error_empty_host".localized
        case .unsupportedScheme: return "smb_error_unsupported_scheme".localized
        case .invalidHost: return "smb_error_invalid_host".localized
        case .invalidPort: return "smb_error_invalid_port".localized
        case .invalidShareName: return "smb_error_invalid_share".localized
        case .invalidPath: return "smb_error_invalid_path".localized
        }
    }

    /// 任意错误（SMBClient / 解析 / 校验）→ 可读文案。
    static func errorMessage(for error: any Error) -> String {
        if let settingsError = error as? SMBSettingsError {
            return validationMessage(for: settingsError)
        }
        if let smbError = error as? SMBError {
            return message(for: smbError)
        }
        if let addressError = error as? SMBAddressError {
            return message(for: addressError)
        }
        return "smb_error_generic".localized
    }
}
