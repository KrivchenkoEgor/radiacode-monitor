import Foundation

// MARK: - Чтение little-endian данных из буфера протокола

struct ByteReader {
    let bytes: [UInt8]
    var pos = 0

    init(_ data: Data) { self.bytes = [UInt8](data) }

    var remaining: Int { bytes.count - pos }
    var restData: Data { Data(bytes[pos..<bytes.count]) }

    mutating func u8() -> UInt8? {
        guard remaining >= 1 else { return nil }
        let v = bytes[pos]; pos += 1; return v
    }
    mutating func u16() -> UInt16? {
        guard remaining >= 2 else { return nil }
        let v = UInt16(bytes[pos]) | (UInt16(bytes[pos + 1]) << 8)
        pos += 2; return v
    }
    mutating func u32() -> UInt32? {
        guard remaining >= 4 else { return nil }
        let v = UInt32(bytes[pos])
            | (UInt32(bytes[pos + 1]) << 8)
            | (UInt32(bytes[pos + 2]) << 16)
            | (UInt32(bytes[pos + 3]) << 24)
        pos += 4; return v
    }
    mutating func i32() -> Int32? {
        guard let v = u32() else { return nil }
        return Int32(bitPattern: v)
    }
    mutating func f32() -> Float? {
        guard let v = u32() else { return nil }
        return Float(bitPattern: v)
    }
    mutating func skip(_ n: Int) -> Bool {
        guard n >= 0, remaining >= n else { return false }
        pos += n; return true
    }
    mutating func string() -> String? {
        guard let n = u8() else { return nil }
        let len = Int(n)
        guard remaining >= len else { return nil }
        let s = String(decoding: bytes[pos..<(pos + len)], as: UTF8.self)
        pos += len
        return s
    }
}

func leU16(_ v: UInt16) -> Data {
    var x = v.littleEndian
    return Data(bytes: &x, count: 2)
}
func leU32(_ v: UInt32) -> Data {
    var x = v.littleEndian
    return Data(bytes: &x, count: 4)
}

// MARK: - Протокол RadiaCode

enum RCCmd: UInt16 {
    case getStatus = 0x0005
    case setExchange = 0x0007
    case getVersion = 0x000A
    case getSerial = 0x000B
    case rdVirtSfr = 0x0824
    case wrVirtSfr = 0x0825
    case rdVirtString = 0x0826
    case wrVirtString = 0x0827
    case rdVirtSfrBatch = 0x082A
    case setTime = 0x0A04
}

enum RCVS: UInt32 {
    case configuration = 2
    case serialNumber = 8
    case dataBuf = 0x100
    case spectrum = 0x200
    case energyCalib = 0x202
}

enum RCVSFR: UInt32 {
    case deviceTime = 0x0504
    case tempDegC = 0x8024
}

enum RCEventId: UInt8 {
    case powerOff = 0, powerOn, lowBatteryShutdown, changeDeviceParams, doseReset,
         userEvent, batteryEmptyAlarm, chargeStart, chargeStop, doseRateAlarm1,
         doseRateAlarm2, doseRateOffscale, doseAlarm1, doseAlarm2, doseOffscale,
         temperatureTooLow, temperatureTooHigh, textMessage, memorySnapshot,
         spectrumReset, countRateAlarm1, countRateAlarm2, countRateOffscale

    var name: String {
        switch self {
        case .powerOff: return "POWER_OFF"
        case .powerOn: return "POWER_ON"
        case .lowBatteryShutdown: return "LOW_BATTERY_SHUTDOWN"
        case .changeDeviceParams: return "CHANGE_DEVICE_PARAMS"
        case .doseReset: return "DOSE_RESET"
        case .userEvent: return "USER_EVENT"
        case .batteryEmptyAlarm: return "BATTERY_EMPTY_ALARM"
        case .chargeStart: return "CHARGE_START"
        case .chargeStop: return "CHARGE_STOP"
        case .doseRateAlarm1: return "DOSE_RATE_ALARM1"
        case .doseRateAlarm2: return "DOSE_RATE_ALARM2"
        case .doseRateOffscale: return "DOSE_RATE_OFFSCALE"
        case .doseAlarm1: return "DOSE_ALARM1"
        case .doseAlarm2: return "DOSE_ALARM2"
        case .doseOffscale: return "DOSE_OFFSCALE"
        case .temperatureTooLow: return "TEMPERATURE_TOO_LOW"
        case .temperatureTooHigh: return "TEMPERATURE_TOO_HIGH"
        case .textMessage: return "TEXT_MESSAGE"
        case .memorySnapshot: return "MEMORY_SNAPSHOT"
        case .spectrumReset: return "SPECTRUM_RESET"
        case .countRateAlarm1: return "COUNT_RATE_ALARM1"
        case .countRateAlarm2: return "COUNT_RATE_ALARM2"
        case .countRateOffscale: return "COUNT_RATE_OFFSCALE"
        }
    }
}

/// Результаты декодирования одной записи DATA_BUF.
enum RCRecord {
    case realTime(countRate: Float, countRateErr: Float, doseRate: Float, doseRateErr: Float,
                  flags: UInt16, realTimeFlags: UInt8)
    case rawData(countRate: Float, doseRate: Float)
    case doseRateDB(count: UInt32, countRate: Float, doseRate: Float, doseRateErr: Float, flags: UInt16)
    case rareData(duration: UInt32, dose: Float, temperature: Float, chargeLevel: Float, flags: UInt16)
    case event(event: RCEventId, param1: UInt8, flags: UInt16)
}

/// Декодер записей DATA_BUF (порт decoders/databuf.py).
enum RCParser {
    static func parseDataBuf(_ data: Data) -> [RCRecord] {
        var r = ByteReader(data)
        var out: [RCRecord] = []
        while r.remaining >= 7 {
            let startPos = r.pos
            guard let _ = r.u8(), let eid = r.u8(), let gid = r.u8(), let _ = r.i32() else { break }
            guard let rec = parseOne(eid: eid, gid: gid, reader: &r) else {
                r.pos = startPos
                break
            }
            if let rec = rec { out.append(rec) }
        }
        return out
    }

    /// Возвращает .some(record) для известных записей, .some(nil) для пропущенных, nil при ошибке.
    private static func parseOne(eid: UInt8, gid: UInt8, reader r: inout ByteReader) -> RCRecord?? {
        if eid == 0 {
            switch gid {
            case 0:
                guard let cr = r.f32(), let dr = r.f32(), let cre = r.u16(), let dre = r.u16(),
                      let flags = r.u16(), let rtf = r.u8() else { return nil }
                return .some(.realTime(countRate: cr, countRateErr: Float(cre) / 10,
                                       doseRate: dr, doseRateErr: Float(dre) / 10,
                                       flags: flags, realTimeFlags: rtf))
            case 1:
                guard let cr = r.f32(), let dr = r.f32() else { return nil }
                return .some(.rawData(countRate: cr, doseRate: dr))
            case 2:
                guard let cnt = r.u32(), let cr = r.f32(), let dr = r.f32(),
                      let dre = r.u16(), let flags = r.u16() else { return nil }
                return .some(.doseRateDB(count: cnt, countRate: cr, doseRate: dr,
                                         doseRateErr: Float(dre) / 10, flags: flags))
            case 3:
                guard let dur = r.u32(), let dose = r.f32(), let traw = r.u16(),
                      let craw = r.u16(), let flags = r.u16() else { return nil }
                let temp = (Float(traw) - 2000) / 100
                let charge = Float(craw) / 100
                return .some(.rareData(duration: dur, dose: dose, temperature: temp,
                                       chargeLevel: charge, flags: flags))
            case 4, 5:
                guard r.skip(16) else { return nil } // UserData / SheduleData (TODO)
                return .some(nil)
            case 6:
                guard r.skip(6) else { return nil }
                return .some(nil)
            case 7:
                guard let ev = r.u8(), let p1 = r.u8(), let flags = r.u16() else { return nil }
                return .some(.event(event: RCEventId(rawValue: ev) ?? .userEvent,
                                    param1: p1, flags: flags))
            case 8, 9:
                guard r.skip(6) else { return nil }
                return .some(nil)
            default:
                return nil
            }
        } else if eid == 1 {
            guard let samples = r.u16(), let _ = r.u32() else { return nil }
            let n = Int(samples)
            switch gid {
            case 1: guard r.skip(8 * n) else { return nil }; return .some(nil)
            case 2: guard r.skip(16 * n) else { return nil }; return .some(nil)
            case 3: guard r.skip(14 * n) else { return nil }; return .some(nil)
            default: return nil
            }
        }
        return nil
    }

    /// Ответ на RD_VIRT_STRING: retcode (u32 == 1), flen (u32), данные.
    static func unwrapVirtString(_ body: Data) -> Data? {
        var r = ByteReader(body)
        guard let retcode = r.u32(), retcode == 1, let flen = r.u32() else { return nil }
        var d = r.restData
        if d.count == Int(flen) + 1 && d.last == 0 { d.removeLast() }
        guard d.count == Int(flen) else { return nil }
        return d
    }

    /// Декодер спектра (порт decoders/spectrum.py).
    static func parseSpectrum(_ body: Data, formatVersion: Int) -> (duration: UInt32, a0: Float, a1: Float, a2: Float, counts: [Int])? {
        guard let payload = unwrapVirtString(body) else { return nil }
        var r = ByteReader(payload)
        guard let ts = r.u32(), let a0 = r.f32(), let a1 = r.f32(), let a2 = r.f32() else { return nil }
        var counts: [Int] = []
        if formatVersion == 0 {
            while r.remaining >= 4 {
                guard let v = r.u32() else { break }
                counts.append(Int(v))
            }
        } else {
            var last = 0
            while r.remaining >= 2 {
                guard let u16 = r.u16() else { break }
                let cnt = Int((u16 >> 4) & 0x0FFF)
                let vlen = Int(u16 & 0x000F)
                for _ in 0..<cnt {
                    var v = 0
                    switch vlen {
                    case 0: v = 0
                    case 1:
                        guard let b = r.u8() else { return (ts, a0, a1, a2, counts) }
                        v = Int(b)
                    case 2:
                        guard let b = r.u8() else { return (ts, a0, a1, a2, counts) }
                        v = last + Int(Int8(bitPattern: b))
                    case 3:
                        guard let b = r.u16() else { return (ts, a0, a1, a2, counts) }
                        v = last + Int(Int16(bitPattern: b))
                    case 4:
                        guard let a = r.u8(), let b = r.u8(), let c = r.u8() else { return (ts, a0, a1, a2, counts) }
                        let delta = (Int(Int8(bitPattern: c)) << 16) | (Int(b) << 8) | Int(a)
                        v = last + delta
                    case 5:
                        guard let b = r.i32() else { return (ts, a0, a1, a2, counts) }
                        v = last + Int(b)
                    default:
                        return (ts, a0, a1, a2, counts)
                    }
                    last = v
                    counts.append(v)
                }
            }
        }
        return (ts, a0, a1, a2, counts)
    }

    /// Разбор GET_VERSION: boot_minor, boot_major, boot_date, target_minor, target_major, target_date.
    static func parseVersion(_ body: Data) -> String? {
        var r = ByteReader(body)
        guard let bm = r.u16(), let bM = r.u16(), let bd = r.string(),
              let tm = r.u16(), let tM = r.u16(), let td = r.string() else { return nil }
        let boot = "\(bM).\(bm) (\(bd))"
        let target = "\(tM).\(tm) (\(td.trimmingCharacters(in: CharacterSet(charactersIn: "\0")))"
        return "boot \(boot), target \(target)"
    }

    static func specFormatVersion(from configuration: String) -> Int {
        for line in configuration.split(separator: "\n") {
            if line.hasPrefix("SpecFormatVersion") {
                let parts = line.split(separator: "=")
                if parts.count >= 2, let v = Int(parts[1].trimmingCharacters(in: .whitespaces)) {
                    return v
                }
            }
        }
        return 1
    }
}
