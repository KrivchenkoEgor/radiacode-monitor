import Foundation
import CoreBluetooth
import Combine

struct DeviceItem: Identifiable {
    let id: UUID
    var name: String
    var rssi: Int
    let peripheral: CBPeripheral
}

final class RadiaCodeManager: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let serviceUUID = CBUUID(string: "E63215E5-7003-49D8-96B0-B024798FB901")
    static let writeUUID = CBUUID(string: "E63215E6-7003-49D8-96B0-B024798FB901")
    static let notifyUUID = CBUUID(string: "E63215E7-7003-49D8-96B0-B024798FB901")

    private var central: CBCentralManager!
    private var connectedPeripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?

    // MARK: Состояние UI
    @Published var devices: [DeviceItem] = []
    @Published var isScanning = false
    @Published var connectedID: UUID?
    @Published var connectedName: String?
    @Published var status = "Bluetooth инициализируется…"
    @Published var fwVersion = ""
    @Published var serial = ""

    // MARK: Показания
    @Published var countRate: Double?
    @Published var countRateErr: Double?
    @Published var doseRate: Double?
    @Published var doseRateErr: Double?
    @Published var temperature: Double?
    @Published var chargeLevel: Double?
    @Published var accumulatedDose: Double?
    @Published var duration: UInt32?
    @Published var lastFlags: UInt16 = 0
    @Published var rtdCount = 0
    @Published var lastUpdate: Date?
    @Published var rareUpdatedAt: Date?
    @Published var lastDB = "—"
    @Published var spectrumCounts: [Int]?
    @Published var spectrumDuration: UInt32 = 0
    @Published var spectrumA0: Double = 0
    @Published var spectrumA1: Double = 0
    @Published var spectrumA2: Double = 0
    @Published var isotopes: [Isotope] = IsotopeDB.load()
    @Published var selectedIsotopeName: String? = nil
    @Published var spectrumPeaks: [SpectrumPeak] = []
    @Published var events: [String] = []
    @Published var logLines: [String] = []

    // MARK: Протокол
    private var responseBuffer = Data()
    private var responseRemaining = 0
    private var pendingHeader: Data?
    private var pendingCompletion: ((Data?) -> Void)?
    private var requestQueue: [(UInt16, Data, (Data?) -> Void)] = []
    private var requestBusy = false
    private var seq: UInt8 = 0
    private var timeoutWork: DispatchWorkItem?
    private var baseTime = Date()
    private var specFormatVersion = 1
    private var pollTimer: Timer?
    private var tempTimer: Timer?
    private var tickerTimer: Timer?
    private var durationBase: UInt32?
    private var durationBaseDate: Date?
    private var lastIntegrateDate: Date?
    private var lastDoseRate: Double?

    private let timeFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    // MARK: - Сканирование и подключение

    func toggleScan() {
        if isScanning { stopScan() } else { startScan() }
    }

    func startScan() {
        guard central.state == .poweredOn else {
            status = "Bluetooth недоступен (\(stateText(central.state)))"
            return
        }
        devices.removeAll()
        central.scanForPeripherals(withServices: [Self.serviceUUID],
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        isScanning = true
        status = "Поиск приборов RadiaCode…"
        logLine("Начат поиск BLE-приборов")
    }

    func stopScan() {
        central.stopScan()
        isScanning = false
        if connectedID == nil { status = "Поиск остановлен" }
        logLine("Поиск остановлен")
    }

    func connect(_ item: DeviceItem) {
        if isScanning { stopScan() }
        if let prev = connectedPeripheral {
            central.cancelPeripheralConnection(prev)
        }
        resetReadings()
        connectedID = item.id
        connectedName = item.name
        status = "Подключение к \(item.name)…"
        let p = item.peripheral
        p.delegate = self
        connectedPeripheral = p
        central.connect(p, options: nil)
        logLine("Подключение к \(item.name)")
    }

    func disconnect() {
        if let p = connectedPeripheral {
            central.cancelPeripheralConnection(p)
        }
    }

    // MARK: - CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            status = "Bluetooth готов"
        case .poweredOff:
            status = "Bluetooth выключен"
            stopPolling()
            isScanning = false
        case .unauthorized:
            status = "Нет разрешения на использование Bluetooth"
        case .unsupported:
            status = "Bluetooth не поддерживается"
        case .resetting:
            status = "Bluetooth перезапускается…"
        case .unknown:
            status = "Bluetooth: неизвестное состояние"
        @unknown default:
            status = "Bluetooth: неизвестное состояние"
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let advName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let name: String
        if let adv = advName, !adv.isEmpty {
            name = adv
        } else {
            name = peripheral.name ?? "RadiaCode"
        }
        let rssiVal = RSSI.intValue
        if let idx = devices.firstIndex(where: { $0.id == peripheral.identifier }) {
            devices[idx].rssi = rssiVal
            if !name.isEmpty { devices[idx].name = name }
        } else {
            devices.append(DeviceItem(id: peripheral.identifier, name: name, rssi: rssiVal, peripheral: peripheral))
            logLine("Найден прибор: \(name) (\(rssiVal) дБм)")
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.delegate = self
        status = "Подключено. Поиск сервисов…"
        logLine("Подключено к \(peripheral.name ?? "прибору")")
        peripheral.discoverServices([Self.serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        status = "Ошибка подключения: \(error?.localizedDescription ?? "неизвестно")"
        logLine("Ошибка подключения: \(error?.localizedDescription ?? "неизвестно")")
        connectedID = nil
        connectedPeripheral = nil
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        logLine("Отключено от \(peripheral.name ?? "прибора")")
        stopPolling()
        connectedID = nil
        connectedPeripheral = nil
        writeChar = nil
        notifyChar = nil
        isReady = false
        status = "Отключено"
        if let pending = pendingCompletion {
            pendingCompletion = nil
            pendingHeader = nil
            requestBusy = false
            pending(nil)
        }
        requestQueue.removeAll()
    }

    private var isReady = false

    // MARK: - CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error = error { logLine("Ошибка поиска сервисов: \(error.localizedDescription)"); return }
        guard let svc = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            logLine("Сервис RadiaCode не найден")
            return
        }
        peripheral.discoverCharacteristics([Self.writeUUID, Self.notifyUUID], for: svc)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error = error { logLine("Ошибка поиска характеристик: \(error.localizedDescription)"); return }
        for ch in service.characteristics ?? [] {
            if ch.uuid == Self.writeUUID { writeChar = ch }
            if ch.uuid == Self.notifyUUID { notifyChar = ch }
        }
        guard let notify = notifyChar else {
            logLine("Notify-характеристика не найдена")
            return
        }
        peripheral.setNotifyValue(true, for: notify)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if characteristic.uuid == Self.notifyUUID {
            if let error = error {
                logLine("Ошибка уведомлений: \(error.localizedDescription)")
                return
            }
            if characteristic.isNotifying {
                logLine("Уведомления включены")
                beginSession()
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == Self.notifyUUID, let data = characteristic.value, !data.isEmpty else { return }
        handleNotification(data)
    }

    // MARK: - Транспорт протокола

    private func handleNotification(_ data: Data) {
        if responseRemaining == 0 {
            guard data.count >= 4 else { return }
            let b = [UInt8](data.prefix(4))
            let len = UInt32(b[0]) | (UInt32(b[1]) << 8) | (UInt32(b[2]) << 16) | (UInt32(b[3]) << 24)
            responseRemaining = 4 + Int(len)
            responseBuffer = Data(data.dropFirst(4))
        } else {
            responseBuffer.append(data)
        }
        responseRemaining -= data.count
        if responseRemaining <= 0 {
            let payload = responseBuffer
            responseBuffer = Data()
            responseRemaining = 0
            finishResponse(payload)
        }
    }

    private func finishResponse(_ payload: Data) {
        timeoutWork?.cancel()
        timeoutWork = nil
        let completion = pendingCompletion
        pendingCompletion = nil
        let header = pendingHeader
        pendingHeader = nil
        requestBusy = false
        if let h = header, payload.count >= 4, Data(payload.prefix(4)) != h {
            logLine("Заголовок ответа не совпал с запросом")
        }
        let body = payload.count >= 4 ? Data(payload.dropFirst(4)) : Data()
        completion?(body)
        processQueue()
    }

    private func execute(_ cmd: UInt16, _ args: Data = Data(), _ completion: @escaping (Data?) -> Void) {
        requestQueue.append((cmd, args, completion))
        processQueue()
    }

    private func processQueue() {
        guard !requestBusy, !requestQueue.isEmpty else { return }
        let (cmd, args, completion) = requestQueue.removeFirst()
        guard let p = connectedPeripheral, let w = writeChar else {
            completion(nil)
            processQueue()
            return
        }
        requestBusy = true
        pendingCompletion = completion
        let seqByte = UInt8(0x80 | Int(seq & 0x1F))
        seq = (seq + 1) & 0x1F
        let header = Data([UInt8(cmd & 0xff), UInt8(cmd >> 8), 0, seqByte])
        pendingHeader = header
        var frame = Data()
        frame.append(leU32(UInt32(header.count + args.count)))
        frame.append(header)
        frame.append(args)
        responseBuffer = Data()
        responseRemaining = 0
        let chunks: [Data] = stride(from: 0, to: frame.count, by: 18).map {
            frame.subdata(in: $0..<min($0 + 18, frame.count))
        }
        for (i, chunk) in chunks.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.005 * Double(i)) {
                p.writeValue(chunk, for: w, type: .withoutResponse)
            }
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.requestBusy else { return }
            self.requestBusy = false
            self.pendingCompletion = nil
            self.pendingHeader = nil
            self.responseBuffer = Data()
            self.responseRemaining = 0
            self.logLine(String(format: "Таймаут ответа (cmd 0x%04X)", cmd))
            completion(nil)
            self.processQueue()
        }
        timeoutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.0, execute: work)
    }

    // MARK: - Сеанс

    private func beginSession() {
        logLine("Инициализация сеанса")
        baseTime = Date().addingTimeInterval(128)
        seq = 0
        execute(RCCmd.setExchange.rawValue, Data([0x01, 0xff, 0x12, 0xff])) { [weak self] _ in
            self?.sendSetTime()
        }
    }

    private func sendSetTime() {
        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date())
        var args = Data()
        args.append(UInt8(comps.day ?? 1))
        args.append(UInt8(comps.month ?? 1))
        args.append(UInt8(max(0, (comps.year ?? 2000) - 2000)))
        args.append(0)
        args.append(UInt8(comps.second ?? 0))
        args.append(UInt8(comps.minute ?? 0))
        args.append(UInt8(comps.hour ?? 0))
        args.append(0)
        execute(RCCmd.setTime.rawValue, args) { [weak self] _ in
            self?.sendDeviceTimeZero()
        }
    }

    private func sendDeviceTimeZero() {
        var args = Data()
        args.append(leU32(RCVSFR.deviceTime.rawValue))
        args.append(leU32(0))
        execute(RCCmd.wrVirtSfr.rawValue, args) { [weak self] _ in
            self?.sendGetVersion()
        }
    }

    private func sendGetVersion() {
        execute(RCCmd.getVersion.rawValue) { [weak self] body in
            guard let self = self else { return }
            if let body = body, let v = RCParser.parseVersion(body) {
                self.fwVersion = v
                self.logLine("Прошивка: \(v)")
            }
            self.readConfiguration()
        }
    }

    private func readConfiguration() {
        execute(RCCmd.rdVirtString.rawValue, leU32(RCVS.configuration.rawValue)) { [weak self] body in
            guard let self = self else { return }
            if let body = body, let data = RCParser.unwrapVirtString(body) {
                let text = String(data: data, encoding: .windowsCP1251) ?? String(decoding: data, as: UTF8.self)
                self.specFormatVersion = RCParser.specFormatVersion(from: text)
                self.logLine("Конфигурация получена, SpecFormatVersion=\(self.specFormatVersion)")
            }
            self.readSerial()
        }
    }

    private func readSerial() {
        execute(RCCmd.rdVirtString.rawValue, leU32(RCVS.serialNumber.rawValue)) { [weak self] body in
            guard let self = self else { return }
            if let body = body, let d = RCParser.unwrapVirtString(body) {
                self.serial = String(decoding: d, as: UTF8.self)
                self.logLine("Серийный номер: \(self.serial)")
            }
            self.startPolling()
        }
    }

    private var pollTickCount = 0

    private func startPolling() {
        isReady = true
        status = "Приём данных…"
        stopPolling()
        pollTickCount = 0
        // Один планировщик сетевых опросов: DATA_BUF каждые 2 с, VSFR-температура — каждый 2-й тик (4 с).
        // Раньше было два таймера по 2 с, и опрос температуры почти всегда пропускался из-за занятости очереди.
        let pt = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in self?.pollSchedulerTick() }
        RunLoop.main.add(pt, forMode: .common)
        pollTimer = pt
        let tk = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(tk, forMode: .common)
        tickerTimer = tk
        pollDataBuf()
        pollTemperature()
    }

    private func pollSchedulerTick() {
        pollDataBuf()
        pollTickCount += 1
        if pollTickCount % 2 == 0 { pollTemperature() }
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
        tempTimer?.invalidate()
        tempTimer = nil
        tickerTimer?.invalidate()
        tickerTimer = nil
    }

    /// Локальное «онлайн»-обновление: время накопления тикает 1 с,
    /// накопленная доза интегрируется по последней измеренной dose_rate (R/h).
    private func tick() {
        guard isReady else { return }
        let now = Date()
        if let base = durationBase, let bd = durationBaseDate {
            duration = base + UInt32(max(0, now.timeIntervalSince(bd)))
        }
        if let lr = lastDoseRate, let last = lastIntegrateDate {
            let dt = now.timeIntervalSince(last)
            if dt > 0 && dt < 30 {
                accumulatedDose = (accumulatedDose ?? 0) + lr * dt / 3600.0
                lastIntegrateDate = now
            }
        }
    }

    private func pollDataBuf() {
        guard connectedPeripheral != nil else { return }
        execute(RCCmd.rdVirtString.rawValue, leU32(RCVS.dataBuf.rawValue)) { [weak self] body in
            guard let self = self else { return }
            guard let body = body, let data = RCParser.unwrapVirtString(body) else {
                self.logLine("DATA_BUF: не удалось разобрать ответ")
                return
            }
            let records = RCParser.parseDataBuf(data)
            if records.isEmpty && !data.isEmpty {
                self.logLine("DATA_BUF: нераспознанные записи (\(data.count) байт): \(data.prefix(24).map { String(format: "%02x", $0) }.joined(separator: " "))")
            }
            self.apply(records)
        }
    }

    private func pollTemperature() {
        guard connectedPeripheral != nil else { return }
        var args = Data()
        args.append(leU32(1))
        args.append(leU32(RCVSFR.tempDegC.rawValue))
        execute(RCCmd.rdVirtSfrBatch.rawValue, args) { [weak self] body in
            guard let self = self, let body = body else { return }
            var r = ByteReader(body)
            guard let flags = r.u32(), flags == 1, let t = r.f32() else { return }
            self.temperature = Double(t)
        }
    }

    func readSpectrum() {
        execute(RCCmd.rdVirtString.rawValue, leU32(RCVS.spectrum.rawValue)) { [weak self] body in
            guard let self = self, let body = body else { return }
            guard let sp = RCParser.parseSpectrum(body, formatVersion: self.specFormatVersion),
                  !sp.counts.isEmpty else {
                self.logLine("Не удалось декодировать спектр")
                return
            }
            self.spectrumCounts = sp.counts
            self.spectrumDuration = sp.duration
            self.spectrumA0 = Double(sp.a0)
            self.spectrumA1 = Double(sp.a1)
            self.spectrumA2 = Double(sp.a2)
            self.spectrumPeaks = IsotopeDB.findPeaks(counts: sp.counts,
                                                     a0: Double(sp.a0),
                                                     a1: Double(sp.a1),
                                                     a2: Double(sp.a2),
                                                     isotopes: self.isotopes)
            self.logLine("Спектр: \(sp.counts.count) каналов, \(sp.counts.reduce(0, +)) отсчётов, \(sp.duration) с, пиков: \(self.spectrumPeaks.count)")
        }
    }

    var selectedIsotopeInfo: Isotope? {
        guard let name = selectedIsotopeName else { return nil }
        return isotopes.first(where: { $0.name == name })
    }

    private func apply(_ records: [RCRecord]) {
        for rec in records {
            switch rec {
            case let .realTime(cr, cre, dr, dre, flags, _):
                countRate = Double(cr)
                countRateErr = Double(cre)
                doseRate = Double(dr)
                lastDoseRate = Double(dr)
                doseRateErr = Double(dre)
                lastFlags = flags
                rtdCount += 1
                lastUpdate = Date()
            case let .rawData(cr, dr):
                countRate = Double(cr)
                doseRate = Double(dr)
                lastUpdate = Date()
            case let .doseRateDB(count, cr, dr, dre, _):
                lastDB = String(format: "count=%u  cr=%.2f cps  dr=%.2e  err=%.1f%%",
                                count, cr, dr, dre)
                lastUpdate = Date()
                logLine(String(format: "DoseRateDB: %@", lastDB))
            case let .rareData(dur, dose, temp, charge, _):
                duration = dur
                durationBase = dur
                durationBaseDate = Date()
                accumulatedDose = Double(dose)
                lastIntegrateDate = Date()
                rareUpdatedAt = Date()
                temperature = Double(temp)
                chargeLevel = Double(charge)
                logLine(String(format: "RareData: заряд=%.2f%% темп=%.2f°C доза=%.2e длит=%us",
                               charge, temp, Double(dose), dur))
            case let .event(ev, p1, flags):
                let line = String(format: "%@  %@ (param=%d, flags=%d)",
                                  timeFmt.string(from: Date()), ev.name, Int(p1), Int(flags))
                events.insert(line, at: 0)
                if events.count > 100 { events.removeLast(events.count - 100) }
                logLine("Событие: \(ev.name) param=\(p1) flags=\(flags)")
            }
        }
    }

    private func resetReadings() {
        countRate = nil; countRateErr = nil; doseRate = nil; doseRateErr = nil
        temperature = nil; chargeLevel = nil; accumulatedDose = nil; duration = nil
        lastFlags = 0; rtdCount = 0; lastUpdate = nil; lastDB = "—"
        spectrumCounts = nil; spectrumDuration = 0
        spectrumA0 = 0; spectrumA1 = 0; spectrumA2 = 0
        spectrumPeaks = []
        selectedIsotopeName = nil
        fwVersion = ""; serial = ""
        events.removeAll()
        rareUpdatedAt = nil
        durationBase = nil; durationBaseDate = nil
        lastIntegrateDate = nil; lastDoseRate = nil
    }

    func logLine(_ s: String) {
        logLines.append("[\(timeFmt.string(from: Date()))] \(s)")
        if logLines.count > 300 { logLines.removeFirst(logLines.count - 300) }
    }

    private func stateText(_ st: CBManagerState) -> String {
        switch st {
        case .poweredOn: return "включён"
        case .poweredOff: return "выключен"
        case .unauthorized: return "нет разрешения"
        case .unsupported: return "не поддерживается"
        case .resetting: return "перезапуск"
        case .unknown: return "неизвестно"
        @unknown default: return "неизвестно"
        }
    }
}
