import pathlib, re
root = pathlib.Path("../KSPlayer/Sources/KSPlayer")
def edit(rel, pairs):
    p = root / rel; s = p.read_text()
    for a, b in pairs: s = s.replace(a, b)
    p.write_text(s)
# FFmpeg 9: AVCodecContext.properties 已移除，关掉闭路字幕探测
edit("MEPlayer/FFmpegDecode.swift", [
    ("if Int32(codecContext.pointee.properties) & FF_CODEC_PROPERTY_CLOSED_CAPTIONS != 0,",
     "if false,"),
])
edit("MEPlayer/Resample.swift", [
    ("private var imgConvertCtx: OpaquePointer?",
     "private var imgConvertCtx: UnsafeMutablePointer<SwsContext>?"),
    ("SWS_BICUBIC,", "Int32(SWS_BICUBIC.rawValue),"),
    ("SWS_FAST_BILINEAR,", "Int32(SWS_FAST_BILINEAR.rawValue),"),
    ("                return nil\n            }\n            CVPixelBufferLockBaseAddress",
     "                return nil as CVPixelBuffer?\n            }\n            CVPixelBufferLockBaseAddress"),
])
for rel in ["MEPlayer/SubtitleDecode.swift", "MEPlayer/ThumbnailController.swift"]:
    edit(rel, [("            avcodec_close(codecContext)\n", "")])
print("patched")
