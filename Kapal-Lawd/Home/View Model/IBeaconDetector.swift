import CoreLocation
import Combine
import SwiftUI

class IBeaconDetector: NSObject, ObservableObject, CLLocationManagerDelegate {
    private var locationManager: CLLocationManager?
    private var beaconRepo = SupabaseBeaconsRepository()
    private var isStop = false
    private var timerScanner: Timer?
    private var restartTimer: Timer? // Timer untuk restart monitoring setiap 3 detik
    
    @ObservedObject private var audioPlayerManager = AVManager.shared
    @Published var isFindBeacon = false
    @Published var detectedBeacons: [DetectedBeacon] = []
    @Published var isSessionActive: Bool = false
    @Published var dataBeacons: [Beacons] = []
    
    // Menambahkan beaconDataList untuk menyimpan RSSI per beacon
    private var beaconDataList: [String: BeaconData] = [:]
    
    override init() {
        super.init()
        locationManager = CLLocationManager()
        locationManager?.delegate = self
        locationManager?.requestAlwaysAuthorization()
        locationManager?.allowsBackgroundLocationUpdates = true
        
        Task {
            await self.fetchBeacons()
        }
    }
    
    private func fetchBeacons() async {
        do {
            let fetchedBeacons = try await beaconRepo.fetchListBeacons()
            DispatchQueue.main.async {
                self.dataBeacons = fetchedBeacons
                self.startMonitoring()
                print("Fetching Beacon: \(fetchedBeacons)")
            }
        } catch {
            print("Error fetching beacons: \(error.localizedDescription)")
            // Handle error appropriately (e.g., show an alert or retry)
        }
    }
    
    func startMonitoring() {
        guard let locationManager = self.locationManager else { return }
        guard !self.dataBeacons.isEmpty else { return }
        
        for beacon in self.dataBeacons {
            if let uuid = UUID(uuidString: beacon.uuid) {
                let beaconRegion = CLBeaconRegion(uuid: uuid, identifier: uuid.uuidString)
                beaconRegion.notifyEntryStateOnDisplay = true
                locationManager.startMonitoring(for: beaconRegion)
                locationManager.startRangingBeacons(satisfying: beaconRegion.beaconIdentityConstraint)
            }
        }
        self.isStop = false
        self.isSessionActive = true
        locationManager.startUpdatingLocation()
        
        // Inisialisasi Timer untuk memproses beacon data setiap 1 detik
        setupTimer()
        
        // Inisialisasi Timer untuk restart monitoring setiap 3 detik
        setupRestartTimer()
    }
    
    func stopMonitoring() {
        guard let locationManager = self.locationManager else { return }
        
        for beacon in self.dataBeacons {
            if let uuid = UUID(uuidString: beacon.uuid) {
                let beaconRegion = CLBeaconRegion(uuid: uuid, identifier: uuid.uuidString)
                locationManager.stopMonitoring(for: beaconRegion)
                locationManager.stopRangingBeacons(satisfying: beaconRegion.beaconIdentityConstraint)
            }
        }
        self.isStop = true
        self.isSessionActive = false
        self.timerScanner?.invalidate()
        self.timerScanner = nil
        
        // Hentikan restart timer jika monitoring dihentikan
        self.restartTimer?.invalidate()
        self.restartTimer = nil
    }
    
    // Helper function to create a unique identifier for a beacon
    func beaconIdentifier(for beacon: CLBeacon) -> String {
        // Modify as needed to include major and minor if necessary
        return "\(beacon.uuid.uuidString.lowercased())"
    }
    
    func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        if !self.isStop {
            if let beaconRegion = region as? CLBeaconRegion {
                locationManager?.startRangingBeacons(satisfying: beaconRegion.beaconIdentityConstraint)
            }
        }
    }
    
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // Keep empty; sufficient to keep the app running in the background
    }
    
    func locationManager(_ manager: CLLocationManager, didChangeAuthorization status: CLAuthorizationStatus) {
        switch status {
        case .authorizedAlways, .authorizedWhenInUse:
            if isSessionActive {
                delay(1) {
                    self.startMonitoring()
                }
            }
        default:
            if isSessionActive {
                stopMonitoring()
            }
        }
    }
    
    func locationManager(_ manager: CLLocationManager, didRange beacons: [CLBeacon], satisfying beaconConstraint: CLBeaconIdentityConstraint) {
        if !self.isStop {
            updateBeaconData(beacons: beacons)
            // print("Collecting: \(beacons)")
        }
    }
    
    // Mengupdate data RSSI untuk setiap beacon
    private func updateBeaconData(beacons: [CLBeacon]) {
        let now = Date()
        for beacon in beacons {
            let beaconId = beacon.uuid.uuidString.lowercased()
            let rssi = Double(beacon.rssi)
            
            if rssi != 0 {
                if var beaconData = beaconDataList[beaconId] {
                    // Memperbarui waktu terakhir terdeteksi
                    beaconData.lastDetected = now
                    
                    // Menambahkan nilai RSSI baru
                    beaconData.rssiValues.append(rssi)
                    
                    // Menyimpan maksimal 3 nilai (3 detik terakhir)
                    if beaconData.rssiValues.count > 3 {
                        beaconData.rssiValues.removeFirst()
                    }
                    
                    beaconDataList[beaconId] = beaconData
                    
                    print("Updated BeaconData for \(beaconId): \(beaconData.rssiValues)")
                } else {
                    // Jika beacon belum ada dalam daftar
                    beaconDataList[beaconId] = BeaconData(rssiValues: [rssi], lastDetected: now)
                    print("Added new BeaconData for \(beaconId): \(beaconDataList[beaconId]?.rssiValues ?? [])")
                }
            }
        }
    }

    
    private func setupTimer() {
        // Pastikan Timer hanya dijadwalkan sekali
        guard timerScanner == nil else { return }
        
        // Menggunakan RunLoop.main agar Timer berjalan di main thread
        self.timerScanner = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            print("Timer fired at \(Date())")
            self.processBeaconData()
        }
        
        // Tambahkan Timer ke RunLoop.main untuk memastikan Timer berjalan
        RunLoop.main.add(timerScanner!, forMode: .common)
    }
    
    private func setupRestartTimer() {
        // Pastikan restartTimer hanya dijadwalkan sekali
        guard restartTimer == nil else { return }
        
        self.restartTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            print("Restarting Monitoring at \(Date())")
            self.restartMonitoring()
        }
        
        RunLoop.main.add(restartTimer!, forMode: .common)
    }
    
    private func restartMonitoring() {
        self.stopMonitoring()
        self.startMonitoring()
    }
    
    // Memproses data beacon dan mengupdate daftar beacon terdeteksi
    private func processBeaconData() {
        var processedBeacons: [DetectedBeacon] = []
        
        for (beaconId, beaconData) in beaconDataList {
            let averageRSSI = beaconData.rssiValues.reduce(0, +) / Double(beaconData.rssiValues.count)
            let distance = self.distanceFromRSSI(rssi: averageRSSI)
            
            print("Processing Beacon \(beaconId): Average RSSI = \(averageRSSI), Distance = \(distance)")
            
            if distance != -1 && distance <= Beacon.maxInRange.rawValue {
                if let tempBeacon = self.dataBeacons.first(where: { $0.uuid.lowercased() == beaconId }) {
                    let detectedBeacon = DetectedBeacon(
                        uuid: beaconId,
                        estimatedDistance: distance,
                        euclideanDistance: distance, // Sesuaikan jika ada kalkulasi lain
                        averageDistance: distance,
                        userPosition: Point(
                            xPosition: tempBeacon.xPosition,
                            yPosition: tempBeacon.yPosition
                        )
                    )
                    processedBeacons.append(detectedBeacon)
                    print("Detected Beacon: \(detectedBeacon)")
                }
            } else {
                // Jika beacon berada di luar jangkauan, hapus dari daftar
                beaconDataList.removeValue(forKey: beaconId)
                print("Removed Beacon \(beaconId) from beaconDataList due to out of range")
            }
        }
        
        // Urutkan beacons dari yang terdekat
        processedBeacons.sort { $0.estimatedDistance < $1.estimatedDistance }
        
        // Update published property di main thread
        DispatchQueue.main.async {
            self.detectedBeacons = processedBeacons
            self.isFindBeacon = !processedBeacons.isEmpty
            print("Detected Beacons List Updated: \(self.detectedBeacons)")
        }
    }

    
    // Fungsi untuk menghitung jarak dari RSSI
    func distanceFromRSSI(rssi: Double) -> Double {
        guard rssi != 0 else {
            return -1.0
        }
        
        let ratio = (-59 - rssi) / (10 * 2)
        let distance = pow(10, ratio)
        
        return distance
    }
    
    private func makeActive() {
        self.isFindBeacon = true
    }
    
    private func makeDisactive() {
        self.isFindBeacon = false
    }
    
    deinit {
        timerScanner?.invalidate()
        restartTimer?.invalidate()
        locationManager?.stopUpdatingLocation()
    }
}
