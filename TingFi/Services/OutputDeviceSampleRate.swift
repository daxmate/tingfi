//
//  OutputDeviceSampleRate.swift
//  TingFi
//
//  输出设备标称采样率的**唯一设备 IO 入口**（macOS 专属，2026-12-09 采样率匹配批）。
//
//  职责单一：查默认输出设备 / 查当前标称采样率 / 查支持列表 / 设置标称采样率。
//  「该不该切」的判定在 OutputSampleRatePolicy（纯函数、有表驱动单测），不在这里。
//  任何 CoreAudio 错误都返回 nil 或 OSStatus，由调用方记日志——本文件不抛、不崩。
//

#if os(macOS)
    import CoreAudio
    import Foundation

    /// 一次设备快照：判定所需的全部输入（同一时刻读取，避免判定期间值漂移）。
    struct OutputSampleRateSnapshot: Equatable, Sendable {
        let deviceID: AudioDeviceID
        /// 当前标称采样率（Hz）
        let currentRate: Double
        /// 设备支持的标称采样率列表（Hz，升序去重）
        let supportedRates: [Double]
    }

    enum OutputDeviceSampleRate {
        /// 系统默认输出设备。无设备（如全部被拔掉）返回 nil。
        static func defaultOutputDevice() -> AudioDeviceID? {
            var address = OutputDeviceSampleRate.address(kAudioHardwarePropertyDefaultOutputDevice)
            var deviceID = AudioDeviceID(0)
            var size = UInt32(MemoryLayout<AudioDeviceID>.size)
            let status = AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                0,
                nil,
                &size,
                &deviceID
            )
            guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
            return deviceID
        }

        /// 当前默认输出设备的快照；任一步失败返回 nil。
        static func snapshot() -> OutputSampleRateSnapshot? {
            guard let deviceID = defaultOutputDevice(),
                  let currentRate = nominalSampleRate(deviceID: deviceID),
                  let supported = availableNominalSampleRates(deviceID: deviceID)
            else { return nil }
            return OutputSampleRateSnapshot(
                deviceID: deviceID,
                currentRate: currentRate,
                supportedRates: supported
            )
        }

        /// 设备当前标称采样率（Hz）。
        static func nominalSampleRate(deviceID: AudioDeviceID) -> Double? {
            var address = OutputDeviceSampleRate.address(kAudioDevicePropertyNominalSampleRate)
            var rate = Float64(0)
            var size = UInt32(MemoryLayout<Float64>.size)
            let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &rate)
            guard status == noErr, rate.isFinite, rate > 0 else { return nil }
            return rate
        }

        /// 设备支持的标称采样率列表（升序去重）。
        ///
        /// HAL 返回的是 AudioValueRange 数组；标称采样率在真实设备上都是离散档
        /// （mMinimum == mMaximum），连续区间时取两端。
        static func availableNominalSampleRates(deviceID: AudioDeviceID) -> [Double]? {
            var address = OutputDeviceSampleRate.address(kAudioDevicePropertyAvailableNominalSampleRates)
            var size = UInt32(0)
            var status = AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size)
            guard status == noErr, size > 0 else { return nil }

            let count = Int(size) / MemoryLayout<AudioValueRange>.size
            guard count > 0 else { return nil }
            var ranges = [AudioValueRange](repeating: AudioValueRange(mMinimum: 0, mMaximum: 0), count: count)
            status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &ranges)
            guard status == noErr else { return nil }

            var rates: [Double] = []
            for range in ranges.prefix(count) {
                for value in [range.mMinimum, range.mMaximum] where value.isFinite && value > 0 {
                    if !rates.contains(where: { abs($0 - value) <= 0.01 }) {
                        rates.append(value)
                    }
                }
            }
            return rates.sorted()
        }

        /// 设置设备标称采样率。返回 CoreAudio 的 OSStatus（调用方只记日志）。
        @discardableResult
        static func setNominalSampleRate(_ rate: Double, deviceID: AudioDeviceID) -> OSStatus {
            guard rate.isFinite, rate > 0 else { return kAudioHardwareIllegalOperationError }
            var address = OutputDeviceSampleRate.address(kAudioDevicePropertyNominalSampleRate)
            var value = Float64(rate)
            return AudioObjectSetPropertyData(
                deviceID,
                &address,
                0,
                nil,
                UInt32(MemoryLayout<Float64>.size),
                &value
            )
        }

        /// 属性地址：标称采样率相关属性一律 global scope + main element。
        private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
            AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
        }
    }
#endif
