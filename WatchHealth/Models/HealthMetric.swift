import HealthKit

struct HealthMetric: Identifiable, Sendable {
    enum Source: Sendable {
        case quantity(HKQuantityType, MetricUnit)
        case sleep
        case electrocardiogram
    }

    let title: String
    let symbol: String
    let source: Source

    var id: String { sampleType.identifier }

    var sampleType: HKSampleType {
        switch source {
        case .quantity(let type, _): return type
        case .sleep: return HKCategoryType(.sleepAnalysis)
        case .electrocardiogram: return HKObjectType.electrocardiogramType()
        }
    }

    private static let vitalSigns: [HealthMetric] = [
        .quantity(.heartRate, "心率", "heart.fill", .perMinute),
        .quantity(.heartRateVariabilitySDNN, "心率变异性（SDNN）", "waveform.path.ecg", .milliseconds),
        .quantity(.oxygenSaturation, "血氧饱和度", "drop.fill", .percent),
        .quantity(.respiratoryRate, "呼吸频率", "lungs.fill", .perMinute),
        .quantity(.appleSleepingWristTemperature, "睡眠腕温", "thermometer.medium", .celsius),
        .init(title: "睡眠分析", symbol: "bed.double.fill", source: .sleep)
    ]

    static let activity: [HealthMetric] = [
        .quantity(.stepCount, "步数", "figure.walk", .steps),
        .quantity(.distanceWalkingRunning, "步行和跑步距离", "map.fill", .meters),
        .quantity(.flightsClimbed, "爬楼层数", "stairs", .floors),
        .quantity(.activeEnergyBurned, "活动能量", "flame.fill", .kilocalories)
    ]

    private static let fitness: [HealthMetric] = [
        .quantity(.restingHeartRate, "静息心率", "heart.fill", .perMinute),
        .quantity(.walkingHeartRateAverage, "步行平均心率", "heart.fill", .perMinute),
        .quantity(.vo2Max, "最大摄氧量", "figure.run", .oxygenUptake)
    ]

    static let ecg = HealthMetric(title: "心电图", symbol: "waveform.path.ecg", source: .electrocardiogram)

    static let hearing: [HealthMetric] = [
        .quantity(.headphoneAudioExposure, "耳机音量", "headphones", .decibels),
        .quantity(.environmentalAudioExposure, "环境音量", "ear.fill", .decibels)
    ]

    static let gait: [HealthMetric] = [
        .quantity(.walkingSpeed, "步行速度", "speedometer", .metersPerSecond),
        .quantity(.walkingStepLength, "步长", "ruler.fill", .centimeters),
        .quantity(.walkingDoubleSupportPercentage, "双脚支撑时间占比", "shoeprints.fill", .percent),
        .quantity(.walkingAsymmetryPercentage, "步行不对称性", "figure.walk", .percent),
        .quantity(.stairAscentSpeed, "上楼速度", "stairs", .metersPerSecond),
        .quantity(.stairDescentSpeed, "下楼速度", "stairs", .metersPerSecond),
        .quantity(.appleWalkingSteadiness, "步行稳定性", "figure.walk", .percent)
    ]

    static let all: [HealthMetric] = vitalSigns + activity + fitness + [ecg] + hearing + gait

    private static func quantity(
        _ identifier: HKQuantityTypeIdentifier, _ title: String, _ symbol: String, _ unit: MetricUnit
    ) -> HealthMetric {
        HealthMetric(title: title, symbol: symbol, source: .quantity(HKQuantityType(identifier), unit))
    }
}

enum MetricUnit: String, Sendable {
    case perMinute = "次/分"
    case milliseconds = "毫秒"
    case percent = "%"
    case celsius = "°C"
    case steps = "步"
    case meters = "米"
    case floors = "层"
    case kilocalories = "千卡"
    case oxygenUptake = "mL/kg/min"
    case decibels = "dB(A)"
    case metersPerSecond = "米/秒"
    case centimeters = "厘米"

    func displayValue(_ number: Double) -> Double {
        self == .percent ? number * 100 : number
    }

    var healthKitUnit: HKUnit {
        switch self {
        case .perMinute: return HKUnit.count().unitDivided(by: .minute())
        case .milliseconds: return .secondUnit(with: .milli)
        case .percent: return .percent()
        case .celsius: return .degreeCelsius()
        case .steps, .floors: return .count()
        case .meters: return .meter()
        case .kilocalories: return .kilocalorie()
        case .oxygenUptake:
            return HKUnit.literUnit(with: .milli)
                .unitDivided(by: .gramUnit(with: .kilo))
                .unitDivided(by: .minute())
        case .decibels: return .decibelAWeightedSoundPressureLevel()
        case .metersPerSecond: return HKUnit.meter().unitDivided(by: .second())
        case .centimeters: return .meterUnit(with: .centi)
        }
    }
}
