import AVKit
import SwiftUI

private struct TrimMonitor: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.player = player
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) {}
}

struct TrimSheet: View {
    let video: URL
    let voice: URL?
    let tracks: Set<RecordingTrack>
    let duration: Double
    @Binding var selection: Range<Double>?
    @Environment(\.dismiss) private var dismiss
    @State private var start = 0.0
    @State private var end = 0.0
    @State private var player = AVPlayer()
    @State private var frames: [Int: CGImage] = [:]
    @State private var error: String?
    @State private var ready = false
    @State private var playing = false
    @State private var position = 0.0
    @State private var observer: Any?
    @State private var revision = 0

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text("裁剪录制").font(.title3.bold())
                Spacer()
                Text("保留 " + timeText(end - start)).monospacedDigit()
            }
            TrimMonitor(player: player)
                .frame(height: 290).background(.black).clipShape(RoundedRectangle(cornerRadius: 9))
            timeline
            HStack {
                endpoint("开始", left: true)
                Spacer()
                Button(playing ? "暂停" : "预览选段", systemImage: playing ? "pause.fill" : "play.fill") {
                    if playing { pause() } else { play() }
                }.disabled(!ready)
                Spacer()
                endpoint("结束", left: false)
            }
            if let error { Text(error).foregroundStyle(.red) }
            Divider()
            HStack {
                Button("重置") { start = 0; end = duration; seek(0) }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("应用裁剪") {
                    selection = start == 0 && end == duration ? nil : start..<end
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(end - start < 0.09999)
            }
        }
        .padding(22).frame(width: 606)
        .task { await prepare() }
        .onDisappear {
            pause()
            if let observer { player.removeTimeObserver(observer); self.observer = nil }
            player.replaceCurrentItem(with: nil)
        }
    }

    private func timeText(_ seconds: Double) -> String {
        let ticks = Int((seconds * 10).rounded())
        return String(format: "%02d:%02d.%d", ticks / 600, ticks / 10 % 60, ticks % 10)
    }

    private func endpoint(_ title: String, left: Bool) -> some View {
        HStack(spacing: 5) {
            Text(title)
            TextField(title, value: Binding(get: { left ? start : end },
                                            set: { change($0, left: left) }),
                      format: .number.precision(.fractionLength(1)).grouping(.never))
                .monospacedDigit().multilineTextAlignment(.trailing).frame(width: 76)
            Text("秒")
        }
    }

    private var timeline: some View {
        GeometryReader { geo in
            let width = geo.size.width - 28
            let x = width * start / duration
            let y = width * end / duration
            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    ForEach(0..<10, id: \.self) { index in
                        Color.black.overlay {
                            if let image = frames[index] {
                                Image(decorative: image, scale: 1).resizable().scaledToFill()
                            }
                        }.clipped()
                    }
                }.frame(width: width).offset(x: 14)
                Color.black.opacity(0.65).frame(width: x).offset(x: 14)
                Color.black.opacity(0.65).frame(width: width - y).offset(x: y + 14)
                Rectangle().strokeBorder(.orange, lineWidth: 3).frame(width: max(0, y-x)).offset(x: x+14)
                Color.white.frame(width: 2).offset(x: 13 + width * position / duration)
                handle(true, width: width).offset(x: x)
                handle(false, width: width).offset(x: y + 14)
            }.coordinateSpace(name: "trim")
        }.frame(height: 52)
    }

    private func handle(_ left: Bool, width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 4).fill(.orange).frame(width: 14)
            .overlay { Capsule().fill(.black.opacity(0.65)).frame(width: 3, height: 19) }
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("trim")).onChanged {
                change(($0.location.x - (left ? 7 : 21)) / width * duration, left: left)
            })
            .accessibilityLabel(left ? "开始时间" : "结束时间")
            .accessibilityValue(timeText(left ? start : end))
            .accessibilityAdjustableAction { direction in
                change((left ? start : end) + (direction == .increment ? 0.1 : -0.1), left: left)
            }
    }

    private func change(_ value: Double, left: Bool) {
        guard value.isFinite else { return }
        let t = (value * 10).rounded() / 10
        if left { start = max(0, min(t, end - 0.1)) }
        else { end = min(duration, max(start + 0.1, t)) }
        seek(left ? start : max(start, end - 1 / 30))
    }

    private func pause() {
        revision += 1
        player.pause()
        playing = false
    }

    private func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 60000)
    }

    private func seek(_ seconds: Double) {
        pause()
        position = seconds
        player.currentItem?.forwardPlaybackEndTime = .invalid
        player.seek(to: time(seconds), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func play() {
        let from = position >= start && position < end - 0.05 ? position : start
        player.currentItem?.forwardPlaybackEndTime = time(end)
        playing = true
        let token = revision
        Task { @MainActor in
            if await player.seek(to: time(from), toleranceBefore: .zero, toleranceAfter: .zero),
               token == revision { player.play() }
        }
    }

    private func prepare() async {
        start = selection?.lowerBound ?? 0
        end = selection?.upperBound ?? duration
        let asset = AVURLAsset(url: video)
        do {
            let composition = AVMutableComposition()
            func add(_ asset: AVAsset, _ type: AVMediaType) async throws {
                guard let track = try await asset.loadTracks(withMediaType: type).first,
                      let target = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)
                else { throw CaptureError.couldNotFinishWriter("无法读取预览轨道。") }
                let range = try await track.load(.timeRange)
                try target.insertTimeRange(range, of: track, at: range.start)
                if type == .video { target.preferredTransform = try await track.load(.preferredTransform) }
            }
            try await add(asset, .video)
            if tracks.contains(.systemAudio) { try await add(asset, .audio) }
            if tracks.contains(.voice), let voice { try await add(AVURLAsset(url: voice), .audio) }
            try Task.checkCancellation()
            player.replaceCurrentItem(with: AVPlayerItem(asset: composition))
            observer = player.addPeriodicTimeObserver(forInterval: time(0.03), queue: .main) { current in
                guard playing, current.isNumeric else { return }
                position = current.seconds
                if position >= end - 0.005 { pause(); position = end }
            }
            ready = true
            seek(start)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.maximumSize = CGSize(width: 224, height: 144)
            generator.appliesPreferredTrackTransform = true
            for i in 0..<10 {
                try Task.checkCancellation()
                frames[i] = try? await generator.image(at: time(duration * (Double(i) + 0.5) / 10)).image
            }
        } catch {
            if !Task.isCancelled { self.error = "预览加载失败，仍可输入起止时间。" }
        }
    }
}
