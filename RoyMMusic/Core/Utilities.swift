import Foundation

extension String {
    /// Case/width-insensitive folding used for matching songs across sources.
    var lxFolded: String {
        let folded = folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: Locale(identifier: "zh_CN")
        )
        return folded
            .replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
            .lowercased()
    }

    var lxTrimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isBlank: Bool {
        lxTrimmed.isEmpty
    }
}

extension TimeInterval {
    /// "3:42"
    var lxClock: String {
        guard isFinite, self >= 0 else { return "0:00" }
        let total = Int(self.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// "1 小时 12 分钟" / "3 分钟" / "42 秒"
    var lxSpokenDuration: String {
        guard isFinite, self > 0 else { return "0 秒" }
        let total = Int(self.rounded())
        if total >= 3600 {
            let hours = total / 3600
            let minutes = (total % 3600) / 60
            return minutes > 0 ? "\(hours) 小时 \(minutes) 分钟" : "\(hours) 小时"
        }
        if total >= 60 {
            let minutes = total / 60
            let seconds = total % 60
            return seconds > 0 ? "\(minutes) 分 \(seconds) 秒" : "\(minutes) 分钟"
        }
        return "\(total) 秒"
    }
}

extension Int64 {
    var lxByteCount: String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useKB, .useGB]
        formatter.countStyle = .file
        formatter.includesUnit = true
        return formatter.string(fromByteCount: self)
    }
}

/// Chinese-friendly greeting for the home screen.
func lxGreeting(for date: Date = Date()) -> String {
    let hour = Calendar.current.component(.hour, from: date)
    switch hour {
    case 0..<5: return "夜深了"
    case 5..<11: return "早上好"
    case 11..<14: return "中午好"
    case 14..<18: return "下午好"
    default: return "晚上好"
    }
}

func lxTodayLabel(for date: Date = Date()) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "zh_CN")
    formatter.dateFormat = "M 月 d 日 · EEEE"
    return formatter.string(from: date)
}
