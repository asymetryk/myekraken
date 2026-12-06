import Foundation
import ScreenCaptureKit
import CoreMedia
import CoreAudio

public final class ScreenCaptureAudioSource: NSObject, AudioSource, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
 public let descriptor: AudioSourceDescriptor; private var stream:SCStream?; private let queue=DispatchQueue(label:"com.myekraken.capture-audio",qos:.userInitiated); private var sink:(any RealtimeSampleSink)?; private var eventHandler: (@Sendable (AudioSourceEvent) -> Void)?; private var eventSent=false; private let audioListStorage=UnsafeMutableRawPointer.allocate(byteCount:16384,alignment:MemoryLayout<AudioBufferList>.alignment); private let leftScratch=UnsafeMutablePointer<Float>.allocate(capacity:8192); private let rightScratch=UnsafeMutablePointer<Float>.allocate(capacity:8192)
 public init(descriptor:AudioSourceDescriptor){self.descriptor=descriptor}
 deinit { audioListStorage.deallocate(); leftScratch.deallocate(); rightScratch.deallocate() }
 public func start(sink:any RealtimeSampleSink, eventHandler: @escaping @Sendable (AudioSourceEvent) -> Void) async throws { self.eventHandler=eventHandler; eventSent=false; let content:SCShareableContent; do { content=try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:true) } catch { throw AudioSourceError.permissionDenied("Screen & System Audio Recording access unavailable. Enable MyEkraken in System Settings > Privacy & Security > Screen & System Audio Recording.") }; let filter:SCContentFilter; switch descriptor { case let .systemAudio(id): guard let d=content.displays.first(where:{$0.displayID.description==id}) else {throw AudioSourceError.unavailable("Selected display unavailable. Refresh displays.")}; filter=SCContentFilter(display:d,excludingApplications:[],exceptingWindows:[]); case let .application(bundle,_): guard let app=content.applications.first(where:{$0.bundleIdentifier==bundle}),let d=content.displays.first else {throw AudioSourceError.unavailable("Selected application is no longer running. Refresh applications.")}; filter=SCContentFilter(display:d,including:[app],exceptingWindows:[]); default: throw AudioSourceError.unsupported("Invalid ScreenCaptureKit descriptor.") }; let config=SCStreamConfiguration(); config.capturesAudio=true; config.excludesCurrentProcessAudio=true; config.width=2; config.height=2; config.minimumFrameInterval=CMTime(value:1,timescale:1); config.queueDepth=2; let s=SCStream(filter:filter,configuration:config,delegate:self); self.sink=sink; do { try s.addStreamOutput(self,type:.audio,sampleHandlerQueue:queue); try await s.startCapture(); stream=s } catch { throw AudioSourceError.failed("Could not start system audio capture: \(error.localizedDescription)") } }
 public func stream(_ stream:SCStream,didOutputSampleBuffer b:CMSampleBuffer,of type:SCStreamOutputType){
  guard type == .audio, let sink, let format=CMSampleBufferGetFormatDescription(b), let asbd=CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee else{return}
  let valid = asbd.mFormatID == kAudioFormatLinearPCM && (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0 && asbd.mBitsPerChannel == 32
  guard valid else { emitOnce("System audio format is not Float32 PCM."); Task { await self.stop() }; return }
  var ablSize = 0
  guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(b, bufferListSizeNeededOut: &ablSize, bufferListOut: nil, bufferListSize: 0, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: nil) == noErr else{return}
  guard ablSize <= 16384 else { return }
  let list = audioListStorage.assumingMemoryBound(to: AudioBufferList.self)
  var retained: CMBlockBuffer?
  guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(b, bufferListSizeNeededOut: &ablSize, bufferListOut: list, bufferListSize: ablSize, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: &retained) == noErr else{return}
  let buffers = UnsafeMutableAudioBufferListPointer(list)
  let count = Int(CMSampleBufferGetNumSamples(b)); guard count > 0, count <= 8192, buffers.count > 0 else{return}
  if asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0 {
   guard let l=buffers[0].mData?.assumingMemoryBound(to: Float.self) else{return}; let r=buffers.count > 1 ? buffers[1].mData?.assumingMemoryBound(to: Float.self) : nil
   sink.writeStereo(left:l, right:r, frameCount:count, sampleRate:asbd.mSampleRate, hostTime:mach_absolute_time())
  } else {
   guard let data=buffers[0].mData?.assumingMemoryBound(to: Float.self) else{return}
   let channels=max(1, Int(asbd.mChannelsPerFrame)); for i in 0..<count { leftScratch[i]=data[i*channels]; rightScratch[i]=channels > 1 ? data[i*channels+1] : leftScratch[i] }
   sink.writeStereo(left:leftScratch, right:channels > 1 ? rightScratch : nil, frameCount:count, sampleRate:asbd.mSampleRate, hostTime:mach_absolute_time())
  }
 }
 public func stop() async { guard let s=stream else {sink=nil; eventHandler=nil; return}; try? await s.stopCapture(); stream=nil; sink=nil; eventHandler=nil }
 public func stream(_ stream:SCStream,didStopWithError error:Error){ emitOnce(error.localizedDescription); Task{await stop()} }
 private func emitOnce(_ message: String) { guard !eventSent else { return }; eventSent=true; eventHandler?(.stopped(errorDescription: message)) }
}
