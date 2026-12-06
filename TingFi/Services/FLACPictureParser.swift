//
//  FLACPictureParser.swift
//  TingFi
//
//  FLAC METADATA_BLOCK_PICTURE（RFC 9639 §8.6）解析的**唯一实现**。
//  两个入口：整段 FLAC 流（校验 fLaC magic + 块头）与裸 PICTURE 块体
//  （Opus/OGG 的 METADATA_BLOCK_PICTURE）。任何越界/畸形一律返回 nil。
//

import Foundation

enum FLACPictureParser {
    /// FLAC 流签名 "fLaC"。
    static let streamMagic = Data([0x66, 0x4C, 0x61, 0x43])
    /// METADATA_BLOCK_HEADER 长度（last-block 标志 + 7 位 type + 24 位长度）。
    static let blockHeaderSize = 4
    /// PICTURE 块的块类型号。
    static let pictureBlockType: UInt8 = 6
    /// PICTURE 体固定字段下限：type(4) + mimeLen(4) + descLen(4) + 宽高深色(16) + dataLen(4)。
    static let minimumPictureBodySize = 32

    /// 整段 FLAC 流 → PICTURE 块内的图片字节；无签名/块越界/无 PICTURE → nil。
    static func pictureImageData(inFLACFile data: Data) -> Data? {
        guard data.count >= streamMagic.count + blockHeaderSize,
              data.prefix(streamMagic.count) == streamMagic
        else { return nil }

        var offset = streamMagic.count
        while data.count - offset >= blockHeaderSize {
            let header = data[offset]
            let isLast = (header & 0x80) != 0
            let blockType = header & 0x7F
            let blockLength = Int(data[offset + 1]) << 16
                | Int(data[offset + 2]) << 8
                | Int(data[offset + 3])
            offset += blockHeaderSize

            // 声明长度必须完整落在剩余字节内，否则视为截断文件
            guard blockLength <= data.count - offset else { return nil }

            if blockType == pictureBlockType {
                let body = data.subdata(in: offset ..< offset + blockLength)
                if let imageData = pictureImageData(inPictureBody: body) {
                    return imageData
                }
            }

            offset += blockLength
            if isLast { break }
        }

        return nil
    }

    /// 裸 PICTURE 块体（不含 METADATA_BLOCK_HEADER）→ 图片字节；任何越界/空图 → nil。
    static func pictureImageData(inPictureBody body: Data) -> Data? {
        guard body.count >= minimumPictureBodySize else { return nil }

        var offset = 0

        // picture type（4 字节，本模块不使用）
        offset += 4

        // MIME type
        guard let mimeLength = readUInt32(body, at: offset) else { return nil }
        offset += 4
        guard Int(mimeLength) <= body.count - offset else { return nil }
        offset += Int(mimeLength)

        // description
        guard let descriptionLength = readUInt32(body, at: offset) else { return nil }
        offset += 4
        guard Int(descriptionLength) <= body.count - offset else { return nil }
        offset += Int(descriptionLength)

        // width + height + color depth + indexed colors（4 × 4 字节）
        guard body.count - offset >= 16 else { return nil }
        offset += 16

        // picture data
        guard let pictureLength = readUInt32(body, at: offset) else { return nil }
        offset += 4
        guard pictureLength > 0, Int(pictureLength) <= body.count - offset else { return nil }

        return body.subdata(in: offset ..< offset + Int(pictureLength))
    }

    /// 大端 UInt32；越界返回 nil。
    private static func readUInt32(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, data.count - offset >= 4 else { return nil }

        return UInt32(data[offset]) << 24
            | UInt32(data[offset + 1]) << 16
            | UInt32(data[offset + 2]) << 8
            | UInt32(data[offset + 3])
    }
}
