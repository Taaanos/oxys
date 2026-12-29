import Foundation

/// Shared VoiceOver label assembly for Grid, Film Strip, and Light Table cells.
public enum PhotoAccessibilityLabel {
    public static func make(
        prefix: String? = nil,
        name: String,
        isMissing: Bool = false,
        isFailed: Bool = false,
        isVideo: Bool = false,
        videoDuration: VideoDuration? = nil,
        livePhrase: String? = nil,
        isPair: Bool = false,
        burstSummary: String? = nil,
        isOnLightTable: Bool = false,
        decision: Decision
    ) -> String {
        [
            prefix,
            name,
            isMissing ? "missing file" : nil,
            !isMissing && isFailed ? "no preview" : nil,
            isVideo ? "video" : nil,
            isVideo ? videoDuration?.spokenSummary : nil,
            livePhrase,
            isPair ? "RAW and JPEG" : nil,
            burstSummary,
            isOnLightTable ? "on Light Table" : nil,
            decision.isUndecided ? nil : decision.summary,
        ].compactMap { $0 }.joined(separator: ", ")
    }
}

public extension Photo {
    /// What VoiceOver says for a cell: "name, RAW and JPEG, burst 2 of 5, 3 stars, red label".
    var cellLabel: String { cellLabel(burst: nil) }

    func cellLabel(
        burst: BurstMember? = nil,
        videoDuration: VideoDuration? = nil,
        livePhoto: LivePhotoCellState? = nil,
        isOnLightTable: Bool = false
    ) -> String {
        let livePhrase: String? = switch livePhoto {
        case .collapsed: "Live Photo"
        case .expandedStill: "Live Photo, expanded"
        case .expandedVideo: "Live Photo video"
        case nil: isLivePhoto ? "Live Photo" : nil
        }
        return PhotoAccessibilityLabel.make(
            name: name,
            isVideo: isVideo,
            videoDuration: videoDuration,
            livePhrase: livePhrase,
            isPair: isPair,
            burstSummary: burst?.spokenSummary,
            isOnLightTable: isOnLightTable,
            decision: decision
        )
    }
}

public extension LightTableItem {
    /// What VoiceOver says for a Light Table cell including its sequence position and availability.
    func cellLabel(
        sequenceIndex: Int,
        totalCount: Int,
        videoDuration: VideoDuration? = nil,
        isFailed: Bool = false
    ) -> String {
        PhotoAccessibilityLabel.make(
            prefix: "Position \(sequenceIndex + 1) of \(totalCount)",
            name: fileName,
            isMissing: availability == .missing,
            isFailed: isFailed,
            isVideo: isVideo,
            videoDuration: videoDuration,
            livePhrase: isLivePhoto ? "Live Photo" : nil,
            isPair: isPair,
            decision: decision
        )
    }
}
