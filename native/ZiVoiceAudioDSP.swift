import Foundation

// Applied to a private mono PCM buffer after capture, never to the input file.
// Neither stage adds samples, boosts the signal, or changes any CoreAudio property.
struct RecognitionAudioOptions: Equatable, Sendable {
    let suppress: Bool
    let limit: Bool
    init(suppress: Bool = false, limit: Bool = false) {
        self.suppress = suppress
        self.limit = limit
    }
    var label: String {
        switch (suppress,limit) {
        case (false,false): return "原音"
        case (true,false): return "降噪"
        case (false,true): return "自动压低强音"
        case (true,true): return "降噪和自动压低强音"
        }
    }
}

final class ZiVoiceAudioDSP {
    private let ns:Bool, agc:Bool
    private let attack:Float, decay:Float, floorUp:Float, floorDown:Float
    private let open:Float, close:Float, release:Float
    private var energy:Float=0, floor:Float=0.000008, attenuation:Float=1, peak:Float=0

    init(sampleRate:Double, noiseSuppression:Bool, automaticGain:Bool) {
        ns=noiseSuppression; agc=automaticGain
        let rate = sampleRate.isFinite ? min(384000,max(8000,sampleRate)) : 16000
        func coeff(_ seconds: Double) -> Float { Float(-expm1(-1/(rate*seconds))) }
        attack=coeff(0.002); decay=coeff(0.055)
        floorUp=coeff(1.4); floorDown=coeff(0.5)
        open=coeff(0.0008); close=coeff(0.23); release=coeff(0.18)
    }
    func process(_ samples:UnsafeMutablePointer<Float>, count:Int) {
        guard count>0, ns || agc else { return }
        for i in 0..<count {
            guard samples[i].isFinite else { samples[i]=0; continue }
            let x=max(-1,min(1,samples[i]))
            var gain:Float=1
            if ns {
                let power=x*x
                energy += (power-energy)*(power>energy ? attack : decay)
                let estimate=min(energy,2*floor)
                floor=max(0.000002,min(0.0016,floor+(estimate-floor)*(estimate<floor ? floorDown : floorUp)))
                // Keep a speech tail instead of muting it at the threshold.
                let ratio=energy/floor
                let target:Float=0.36+0.64*max(0,min(1,(ratio-1.25)/1.9))
                attenuation += (target-attenuation)*(target>attenuation ? open : close)
                gain=min(1,max(0,attenuation))
            }
            if agc {
                // Peak follower on the unmodified input. Instant attack, slow release,
                // continuous soft knee. No make-up gain, even after long silence.
                peak=max(abs(x),peak*(1-release))
                if peak>0.42 {
                    let excess=peak-0.42
                    gain *= (0.42+excess/(1+excess/0.42))/peak
                }
            }
            samples[i]=x*min(1,max(0,gain))
        }
    }
}
