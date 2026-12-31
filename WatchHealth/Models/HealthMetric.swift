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

    static let sleep = HealthMetric(title: "睡眠分析", symbol: "bed.double.fill", source: .sleep)
    static let heartRate = HealthMetric.quantity(.heartRate, "心率", "heart.fill", .perMinute)
    static let exerciseTime = HealthMetric.quantity(.appleExerciseTime, "锻炼时间", "figure.run", .minutes)

    static let bodyMetrics: [HealthMetric] = [
        .quantity(.heartRateVariabilitySDNN, "心率变异性（SDNN）", "waveform.path.ecg", .milliseconds),
        heartRate,
        .quantity(.restingHeartRate, "静息心率", "heart.fill", .perMinute),
        .quantity(.respiratoryRate, "呼吸频率", "lungs.fill", .perMinute),
        .quantity(.oxygenSaturation, "血氧饱和度", "drop.fill", .percent),
        .quantity(.appleSleepingWristTemperature, "睡眠腕温", "thermometer.medium", .celsius),
        .quantity(.walkingHeartRateAverage, "步行平均心率", "figure.walk", .perMinute),
        .quantity(.heartRateRecoveryOneMinute, "1 分钟心率恢复", "heart.circle.fill",
                  HKQuantityType(.heartRateRecoveryOneMinute).is(compatibleWith: .count()) ? .heartRateDrop : .perMinute),
        .quantity(.vo2Max, "最大摄氧量", "figure.run", .oxygenUptake),
        .quantity(.bodyMass, "体重", "scalemass.fill", .kilograms)
    ]

    static let activity: [HealthMetric] = [
        .quantity(.stepCount, "步数", "figure.walk", .steps),
        .quantity(.distanceWalkingRunning, "步行和跑步距离", "map.fill", .meters),
        .quantity(.flightsClimbed, "爬楼层数", "stairs", .floors),
        .quantity(.activeEnergyBurned, "活动能量", "flame.fill", .kilocalories),
        .quantity(.timeInDaylight, "日光照射时间", "sun.max.fill", .minutes),
        exerciseTime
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

    static let otherMetrics: [HealthMetric] = [sleep, ecg] + activity + hearing + gait
    static let all = bodyMetrics + otherMetrics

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
    case minutes = "分钟"
    case kilograms = "千克"
    case heartRateDrop = "次"
    case oxygenUptake = "mL/kg/min"
    case decibels = "dB(A)"
    case metersPerSecond = "米/秒"
    case centimeters = "厘米"

    var displayName: String {
        switch self {
        case .celsius: return rawValue
        case .oxygenUptake: return "毫升/千克/分"
        case .decibels: return "A 计权分贝"
        default: return rawValue
        }
    }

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
        case .minutes: return .minute()
        case .kilograms: return .gramUnit(with: .kilo)
        case .heartRateDrop: return .count()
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
