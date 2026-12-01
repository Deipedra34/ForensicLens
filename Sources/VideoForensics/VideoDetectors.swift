import ForensicLens
import AudioForensics

/// Calibration profiles and narrative wording for the checks only video
/// analysis runs, added on top of the built-in image detectors' so the
/// calibrated confidence and the narrative treat them like any other check.
public enum VideoDetectors {
    public static let profiles: [DetectorProfile] = [
        DetectorProfile(
            analyzerID: GOPFinding.analyzerID, family: .encodingStructure, scoreCeiling: 95, localizes: false, reliability: 0.5,
            reliabilityNote: "Variable frame rate recording, frames dropped during capture, and re-encoding by an app or platform disturb the encoding structure without any editing."
        ),
        DetectorProfile(
            analyzerID: "prnutemporal", family: .sensorNoise, scoreCeiling: 100, localizes: false, reliability: 0.6,
            reliabilityNote: "Video compression, fast motion, dark scenes, and digital stabilization weaken the sensor-noise pattern; it needs fairly static, well-lit footage at the original resolution."
        ),
    ]

    public static let wordings: [DetectorWording] = [
        DetectorWording(
            analyzerID: GOPFinding.analyzerID,
            name: "the encoding-structure check",
            looksFor: "checks keyframe spacing, timestamps, and how frames are predicted from each other for the marks that cutting, inserting, or splicing video leaves",
            flagMeaning: "The way the video is encoded breaks or changes partway through, which cutting frames out, inserting a segment, or splicing in separately encoded material tends to cause.",
            caveat: "Variable frame rate recording, dropped frames, and re-encoding by an app or platform can disturb the encoding structure without any editing."
        ),
        DetectorWording(
            analyzerID: "prnutemporal",
            name: "the cross-frame sensor-noise check",
            looksFor: "compares the camera sensor's faint noise pattern between frames across the video",
            flagMeaning: "Part of the video doesn't share the sensor-noise pattern of the rest, as if it was recorded with a different camera, or generated or re-rendered.",
            caveat: "Heavy compression, fast motion, dark scenes, and digital stabilization weaken the pattern and can make frames disagree without any editing."
        ),
    ]

    /// The built-in catalog plus the video checks and the audio track's checks.
    public static let catalog = DetectorCatalog.builtIn.adding(profiles: profiles + AudioDetectors.profiles, wordings: wordings + AudioDetectors.wordings)
}
