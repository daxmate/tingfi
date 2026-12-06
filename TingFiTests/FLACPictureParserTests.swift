//
//  FLACPictureParserTests.swift
//  TingFiTests
//
//  FLAC METADATA_BLOCK_PICTURE 统一严格解析器的语义锁：
//  签名/块边界/PICTURE 体内各长度字段任一越界 → nil；良构 → 逐字节原样出图。
//

import Foundation
import Testing

@testable import TingFi

struct FLACPictureParserTests {
    /// 1x1 透明 PNG（作为图片 payload，解析器只负责切字节，不解码）。
    private static let pngData = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
    )!

    // MARK: - 构造器

    private func be32(_ value: Int) -> Data {
        Data([
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF),
        ])
    }

    private func pictureBody(
        mime: String = "image/png",
        description: String = "",
        image: Data,
        declaredMimeLength: Int? = nil,
        declaredDescriptionLength: Int? = nil,
        declaredDataLength: Int? = nil
    ) -> Data {
        var body = Data()
        body.append(contentsOf: be32(3)) // front cover
        body.append(contentsOf: be32(declaredMimeLength ?? mime.utf8.count))
        body.append(contentsOf: Data(mime.utf8))
        body.append(contentsOf: be32(declaredDescriptionLength ?? description.utf8.count))
        body.append(contentsOf: Data(description.utf8))
        body.append(contentsOf: be32(1)) // width
        body.append(contentsOf: be32(1)) // height
        body.append(contentsOf: be32(32)) // depth
        body.append(contentsOf: be32(0)) // indexed colors
        body.append(contentsOf: be32(declaredDataLength ?? image.count))
        body.append(contentsOf: image)
        return body
    }

    private func flacFile(
        blocks: [(type: UInt8, payload: Data, isLast: Bool)],
        declaredLengths: [Int]? = nil
    ) -> Data {
        var file = Data("fLaC".utf8)
        for (index, block) in blocks.enumerated() {
            var header: UInt8 = block.type
            if block.isLast { header |= 0x80 }
            let length = declaredLengths?[index] ?? block.payload.count
            file.append(header)
            file.append(UInt8((length >> 16) & 0xFF))
            file.append(UInt8((length >> 8) & 0xFF))
            file.append(UInt8(length & 0xFF))
            file.append(contentsOf: block.payload)
        }
        return file
    }

    private func singlePictureFile(body: Data, declaredBlockLength: Int? = nil) -> Data {
        var file = Data("fLaC".utf8)
        file.append(0x86) // last-block + PICTURE(6)
        let length = declaredBlockLength ?? body.count
        file.append(UInt8((length >> 16) & 0xFF))
        file.append(UInt8((length >> 8) & 0xFF))
        file.append(UInt8(length & 0xFF))
        file.append(contentsOf: body)
        return file
    }

    // MARK: - 良构

    @Test("良构 PICTURE 文件：切出完整图片字节")
    func wellFormedFileExtractsImage() {
        let body = pictureBody(image: Self.pngData)
        let file = singlePictureFile(body: body)
        #expect(FLACPictureParser.pictureImageData(inFLACFile: file) == Self.pngData)
    }

    @Test("PICTURE 不在首块、中间有 VORBIS_COMMENT：仍出图")
    func pictureAfterOtherBlocks() {
        let streamInfo = Data(repeating: 0, count: 34)
        let comment = Data("reference libFLAC".utf8)
        let body = pictureBody(description: "封面", image: Self.pngData)
        let file = flacFile(blocks: [
            (type: 0, payload: streamInfo, isLast: false),
            (type: 4, payload: comment, isLast: false),
            (type: 6, payload: body, isLast: true),
        ])
        #expect(FLACPictureParser.pictureImageData(inFLACFile: file) == Self.pngData)
    }

    @Test("裸 PICTURE 体入口：良构切出图片字节")
    func wellFormedBodyExtractsImage() {
        #expect(FLACPictureParser.pictureImageData(inPictureBody: pictureBody(image: Self.pngData)) == Self.pngData)
    }

    // MARK: - 严格语义（nil）

    @Test("无 fLaC magic：返回 nil")
    func missingMagicReturnsNil() {
        var file = Data("FLAC".utf8) // 大小写不符，实为无效 magic
        file.append(contentsOf: singlePictureFile(body: pictureBody(image: Self.pngData)).dropFirst(4))
        #expect(FLACPictureParser.pictureImageData(inFLACFile: file) == nil)
    }

    @Test("块声明长度大于剩余字节（截断文件）：返回 nil")
    func blockLengthBeyondFileReturnsNil() {
        let body = pictureBody(image: Self.pngData)
        let file = singlePictureFile(body: body, declaredBlockLength: body.count + 100)
        #expect(FLACPictureParser.pictureImageData(inFLACFile: file) == nil)
    }

    @Test("块声明长度小于真实 payload（读穿风险）：返回 nil")
    func blockLengthShorterThanPayloadReturnsNil() {
        let body = pictureBody(image: Self.pngData)
        let file = singlePictureFile(body: body, declaredBlockLength: body.count - 5)
        #expect(FLACPictureParser.pictureImageData(inFLACFile: file) == nil)
    }

    @Test("PICTURE 体 MIME 长度越界：返回 nil")
    func mimeLengthBeyondBodyReturnsNil() {
        let body = pictureBody(image: Self.pngData, declaredMimeLength: 9999)
        #expect(FLACPictureParser.pictureImageData(inPictureBody: body) == nil)
        #expect(FLACPictureParser.pictureImageData(inFLACFile: singlePictureFile(body: body)) == nil)
    }

    @Test("PICTURE 体描述长度越界：返回 nil")
    func descriptionLengthBeyondBodyReturnsNil() {
        let body = pictureBody(image: Self.pngData, declaredDescriptionLength: 9999)
        #expect(FLACPictureParser.pictureImageData(inPictureBody: body) == nil)
        #expect(FLACPictureParser.pictureImageData(inFLACFile: singlePictureFile(body: body)) == nil)
    }

    @Test("PICTURE 体图片长度越界（截断）：返回 nil")
    func pictureLengthBeyondBodyReturnsNil() {
        let body = pictureBody(image: Self.pngData, declaredDataLength: Self.pngData.count + 1)
        #expect(FLACPictureParser.pictureImageData(inPictureBody: body) == nil)
        #expect(FLACPictureParser.pictureImageData(inFLACFile: singlePictureFile(body: body)) == nil)
    }

    @Test("图片数据为空：返回 nil")
    func emptyPictureDataReturnsNil() {
        let body = pictureBody(image: Data())
        #expect(FLACPictureParser.pictureImageData(inPictureBody: body) == nil)
    }

    @Test("PICTURE 体不足固定字段下限：返回 nil")
    func shortBodyReturnsNil() {
        #expect(FLACPictureParser.pictureImageData(inPictureBody: Data(repeating: 0, count: 31)) == nil)
    }

    @Test("无 PICTURE 块（仅 STREAMINFO）：返回 nil")
    func noPictureBlockReturnsNil() {
        let file = flacFile(blocks: [
            (type: 0, payload: Data(repeating: 0, count: 34), isLast: true),
        ])
        #expect(FLACPictureParser.pictureImageData(inFLACFile: file) == nil)
    }

    @Test("last-block 之后不再继续找：末块不是 PICTURE 时返回 nil")
    func stopsAtLastBlock() {
        let body = pictureBody(image: Self.pngData)
        let streamInfo = Data(repeating: 0, count: 34)
        // 声明末块为 STREAMINFO，其后追加的 PICTURE 属于非法尾部，不得被读到
        var file = flacFile(blocks: [
            (type: 0, payload: streamInfo, isLast: true),
        ])
        file.append(0x86)
        file.append(UInt8((body.count >> 16) & 0xFF))
        file.append(UInt8((body.count >> 8) & 0xFF))
        file.append(UInt8(body.count & 0xFF))
        file.append(contentsOf: body)
        #expect(FLACPictureParser.pictureImageData(inFLACFile: file) == nil)
    }
}
