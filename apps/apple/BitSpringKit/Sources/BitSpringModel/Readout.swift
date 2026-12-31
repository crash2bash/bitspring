import Foundation

/// What the signal lamp says: the file reaches the DAC untouched, it is processed, it failed, or
/// nothing plays.
public enum Tone: Sendable, Hashable {
    case ok, dsp, alarm, off
}

/// What reaches the DAC, in the two colours that mean it: what the play key, the current queue
/// row and the backdrop's glow go by.
public enum SignalState: Sendable, Hashable {
    case none, bitPerfect, processed

    /// As the web page's `signalState`: bit-perfect when the DAC gets the file's own samples
    /// (no software volume, the iPhone's volume at maximum, no crossfade under way, and no
    /// output error: DoP muted for the volume, a DAC unplugged).
    public init(now: NowPlaying?, status: Status, platform: Platform = .current) {
        // An output error (DoP muted for the volume, the DAC unplugged): nothing reaches the DAC,
        // so neither colour.
        guard status.hasLiveSignal, status.error == nil, let now else {
            self = .none
            return
        }
        if now.signalNow(status).bitPerfect && status.volumeDb == nil && status.systemVolumeAtUnity(platform) && !status.crossfading {
            self = .bitPerfect
        } else {
            self = .processed
        }
    }
}

extension NowPlaying {
    /// Whether the path is bit-perfect and the source loses bits on the way in, as it stands now
    /// (as api.ts `signalNow`): a 32-bit file's significant bits are known only once some of it
    /// is decoded, which can be a moment after the start, so the status says where it stands
    /// (once it speaks of this track); else the signal's own count.
    public func signalNow(_ status: Status) -> (bitPerfect: Bool, sourceTruncated: Bool) {
        let live = status.active && rev == status.nowRev
        return (
            bitPerfect: (live ? status.bitPerfect : nil) ?? signal.bitPerfect,
            sourceTruncated: (live ? status.sourceTruncated : nil) ?? signal.sourceTruncated
        )
    }
}

/// One node of the File → Engine → DAC → Headphones chain: its name and what it does.
public struct ChainNode: Sendable, Hashable {
    public var name: String
    public var detail: String
}

/// The signal readout in words, worked out from what plays the way Display.svelte does it (and
/// Android's Readout.kt): the lamp, the big numbers, the "File: …" line, the chain and the
/// sentence that sums it up.
public struct Readout: Sendable, Hashable {
    public var tone: Tone
    public var lamp: String
    /// "FiiO Q7, USB"
    public var place: String?
    /// The big numbers: rate and bits, or a DSD name with "DoP". Nil: nothing plays ("– –").
    public var rate: String?
    public var bits: String?
    public var dsd: String?
    /// "File: 192 kHz, 24-bit, FLAC"; the title of a track waiting to resume (``restored``).
    public var source: String
    public var restored = false
    public var chain: [ChainNode]?
    /// The three links between the four nodes: a reason when the link alters the signal.
    public var links: [String?]
    public var verdict: String
    /// "FLAC 192/24 → 192/32": the one-line form, for the strip under a cover.
    public var rates: String?
    /// The big numbers are the DAC's own format, so they can be captioned as such: on a Mac,
    /// whose Core Audio says what the device runs at (its physical format, shared or hog mode),
    /// and not over Bluetooth or AirPlay, nor to a virtual or aggregate device (no DAC of its
    /// own to speak for). Not on
    /// an iPhone or iPad: iOS tells only the format of the stream handed to it (32-bit float),
    /// never what a wired DAC gets.
    public var atDac = false

    /// `playerError`: the player's own error (a track that didn't start), shown before the core's.
    /// `testing`: what plays is the channel test, not a track. `restoredTitle`: the track waiting
    /// to resume, with nothing loaded (``PlayerStore/waiting``).
    public init(now: NowPlaying?, status: Status, deviceName: String, playerError: String? = nil, testing: Bool = false, restoredTitle: String? = nil, strings s: Strings, platform: Platform = .current) {
        let signal = (status.hasLiveSignal || testing) ? now?.signal : nil
        // (A DTS-CD is what the engine says, not its FLAC or WAV.)
        let format = now.flatMap { signal?.sourceFormat ?? Format.formatOf($0.path) }
        let layout = signal.flatMap { $0.layout == "Stereo" ? nil : s.layoutName($0.layout) }

        var trackLevel: Level?
        if let now, let signal {
            if status.active && now.rev == status.nowRev, let level = status.level {
                trackLevel = level
            } else if let basis = signal.levelBasis, let db = signal.levelDb {
                trackLevel = Level(db: db, basis: basis, limited: signal.levelLimited)
            }
        }

        var processing: [String] = []
        if let signal {
            if let dsdRate = signal.dsdRate, !signal.dop {
                processing.append(s.t("step.dsdToPcm", ["dsd": Format.dsdName(dsdRate), "rate": s.khz(signal.sourceRate)]))
            }
            if let downmix = signal.downmix {
                processing.append(s.t("step.downmix", ["from": s.layoutName(signal.layout), "to": s.layoutName(downmix.to), "db": s.num(downmix.gainDb)]))
            }
            if signal.resampled {
                var rates: [String: String?] = ["from": s.khz(signal.sourceRate), "to": s.khz(signal.deviceRate)]
                switch signal.upsampleFilter {
                case "apodizing":
                    processing.append(s.t("step.resampleApodizing", rates))
                case nil:
                    processing.append(s.t("step.resample", rates))
                case let filter?:
                    rates["length"] = s.t("enh.len.\(signal.upsampleTaps.map(String.init) ?? "")")
                    processing.append(s.t(filter == "linear" ? "step.resampleLinear" : "step.resampleMinimum", rates))
                }
            }
            if let eq = signal.eq { processing.append(s.t(signal.eqLinear ? "step.eqLinear" : "step.eq", ["name": eq])) }
            if let ir = signal.convolution { processing.append(s.t("step.convolution", ["name": ir])) }
            if let crossfeed = signal.crossfeed { processing.append(s.t("step.crossfeed.\(crossfeed)")) }
            if let db = signal.headroomDb {
                processing.append(s.t(signal.headroomMeasured ? "step.headroom" : "step.headroomPending", ["db": s.num(db)]))
            }
            if let hz = signal.restoreFromHz { processing.append(s.t("step.restore", ["rate": s.khz(hz)])) }
            if let level = trackLevel {
                // A gain shows its sign: +2.1 dB lifts a quiet track, −6.3 dB tames a loud one.
                let db = (level.db > 0.05 ? "+" : "") + s.num(level.db)
                let limited = level.limited && level.basis != "peak" ? "Limited" : ""
                processing.append(s.t("step.level.\(level.basis)\(level.basis == "unknown" ? "" : limited)", ["db": db]))
            }
            if let dsdOut = signal.dsdOut {
                processing.append(s.t(signal.dsdOutOrder == 5 ? "step.pcmToDsd5" : "step.pcmToDsd7", ["dsd": "DSD\(dsdOut)", "rate": s.khz(signal.deviceRate)]))
            }
        }
        if signal != nil, let volume = status.volumeDb {
            processing.append(s.t("step.volume", ["db": volume <= -120 ? "−∞" : s.num(volume)]))
        }

        // The path is bit-perfect and no software volume scales the samples; `exact` when the
        // iPhone's own volume doesn't either.
        let live = signal != nil ? now?.signalNow(status) : nil
        let exactAtUnity = live?.bitPerfect == true && status.volumeDb == nil
        let exact = exactAtUnity && status.systemVolumeAtUnity(platform)
        let decode = live?.sourceTruncated == true ? s.truncation(signal) : nil
        let toDac: String? = signal.flatMap { signal in
            let all = s.list(processing + [signal.exclusive ? nil : s.osMixer(platform)])
            return all.isEmpty ? nil : all
        }
        let out: String? = switch signal?.transport {
        case "Bluetooth": s.t("step.bluetooth")
        case "AirPlay": s.t("step.airplay")
        default: nil
        }
        let clipping = (status.peakDb ?? -200) > -0.1
        let dsdShown: String? = if let signal, signal.dop, let rate = signal.dsdRate {
            Format.dsdName(rate)
        } else if let out = signal?.dsdOut {
            "DSD\(out)"
        } else {
            nil
        }
        let error = playerError ?? status.error.map(s.errorText)

        if error != nil {
            (tone, lamp) = (.alarm, s.t("lamp.error"))
        } else if restoredTitle != nil {
            (tone, lamp) = (.off, s.t("signal.resumeReady"))
        } else if signal == nil {
            (tone, lamp) = (.off, s.t("lamp.noSignal"))
        } else if testing {
            (tone, lamp) = (.ok, s.t("test.title"))
        } else if clipping {
            (tone, lamp) = (.alarm, s.t("lamp.clipping"))
        } else if status.crossfading {
            (tone, lamp) = (.dsp, s.t("lamp.crossfade"))
        } else if exact {
            (tone, lamp) = (.ok, s.t("signal.bitPerfect"))
        } else if !processing.isEmpty {
            (tone, lamp) = (.dsp, s.t("signal.processing"))
        } else if signal!.sourceLossy && signal!.exclusive {
            (tone, lamp) = (.ok, s.t("lamp.unchanged"))
        } else {
            (tone, lamp) = (.dsp, s.t("lamp.altered"))
        }

        func steady() -> String {
            guard let signal else { return s.t("verdict.empty") }
            if exact && signal.dop { return s.t("verdict.dop") }
            let noDsdOut = signal.dsdOutNote.map { s.t("verdict.noDsdOut", ["reason": s.dsdOutNoteText($0)]) }
            // iOS may scale the samples by the system volume (unless the DAC takes the volume itself).
            if exactAtUnity && !status.systemVolumeAtUnity(platform) {
                return s.sentences(s.t("verdict.iosVolume"), noDsdOut)
            }
            if exact {
                // A wired DAC with the iPhone slider below maximum: iOS may scale the samples if the
                // keys move this DAC's volume (and doesn't if it locks them, as for the FiiO Q7).
                let wiredHint = (status.wiredVolume ?? 1) < 0.999 ? s.t("verdict.iosVolumeWired") : nil
                return s.sentences(s.t(signal.transport == "Network" ? "verdict.network" : "verdict.bitPerfect"), wiredHint, noDsdOut)
            }
            let reasons = s.list(decode, toDac, out)
            if reasons.isEmpty && signal.sourceLossy { return s.sentences(s.t("verdict.lossy"), noDsdOut) }
            return s.sentences(
                s.t(processing.isEmpty ? "verdict.changed" : "verdict.processed", ["reasons": reasons]),
                clipping ? s.t("verdict.clip") : nil,
                signal.dsdNote.map { s.t("verdict.noDop", ["reason": s.dsdNoteText($0)]) },
                noDsdOut
            )
        }

        if let error {
            verdict = error
        } else if restoredTitle != nil {
            verdict = s.t("signal.resumeHint")
        } else if signal == nil {
            verdict = s.t("verdict.empty")
        } else if testing {
            verdict = s.t("verdict.test")
        } else if status.crossfading {
            verdict = s.sentences(s.t("verdict.crossfade"), exact ? s.t("verdict.crossfadeAfter") : steady())
        } else {
            verdict = steady()
        }

        if let signal {
            if testing {
                source = s.t("source.test")
            } else if let dsdRate = signal.dsdRate {
                let mhz = "\(s.num(Double(dsdRate) / 1e6, maxFraction: 2)) \(s.t("unit.mhz"))"
                source = s.t("source.file", ["details": s.list(Format.dsdName(dsdRate), mhz, format, layout)])
            } else {
                let bits = signal.sourceBits.map { s.t("source.bits", ["bits": String($0)]) }
                source = s.t("source.file", ["details": s.list("\(s.khz(signal.sourceRate)) \(s.t("unit.khz"))", bits, format, layout)])
            }
            chain = [
                ChainNode(name: s.t("chain.file"), detail: format ?? s.t("chain.test")),
                ChainNode(name: s.t("chain.engine"), detail: s.t(processing.isEmpty ? "chain.unchanged" : "chain.processing")),
                ChainNode(name: s.deviceLabel(deviceName), detail: s.t(signal.integerMode ? "chain.integer" : signal.dacFloat ? "chain.float" : "chain.hal")),
                ChainNode(name: s.t("chain.headphones"), detail: s.t(out != nil ? "chain.lossy" : "chain.lossless")),
            ]
            place = s.list(s.deviceLabel(deviceName), s.transportLabel(signal.transport))
            rate = dsdShown == nil ? s.khz(signal.deviceRate) : nil
            bits = dsdShown == nil ? signal.dacBits.map(String.init) : nil
            let from = signal.dsdRate.map(Format.dsdName) ?? ([s.khz(signal.sourceRate)] + [signal.sourceBits.map(String.init)].compactMap { $0 }).joined(separator: "/")
            let to = dsdShown.map { "\($0) DoP" } ?? "\(s.khz(signal.deviceRate))/\(signal.dacBits.map(String.init) ?? "?")"
            let same = to == from || to == "\(from) DoP"
            rates = testing ? nil : [format, same ? to : "\(from) → \(to)"].compactMap { $0 }.joined(separator: " ")
            atDac = platform == .mac && !["Bluetooth", "AirPlay", "Virtual", "Aggregate"].contains(signal.transport)
        } else {
            source = restoredTitle ?? s.t("source.waiting")
            restored = restoredTitle != nil
            chain = nil
            place = nil
            rate = nil
            bits = nil
            rates = nil
        }
        dsd = dsdShown
        links = [decode, toDac, out]
    }
}

extension Status {
    /// Below maximum iOS may scale the samples. The core reports the volume only where it can
    /// (the speaker, Bluetooth…): on a wired DAC iOS hands it to the DAC or locks it at full
    /// scale, and there it is nil. Full from 0.999, as the engine counts it for DoP (the
    /// slider's float isn't always 1). The Mac's system volume never touches an exclusive stream.
    public func systemVolumeAtUnity(_ platform: Platform = .current) -> Bool {
        switch platform {
        case .iPhone: (systemVolume ?? 1) >= 0.999
        case .mac: true
        }
    }
}
