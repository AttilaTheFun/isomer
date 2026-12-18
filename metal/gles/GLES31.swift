// OpenGL ES 3.1's functions and constants, as far as the backend uses
// them, declared with `@_extern(c)`: they resolve against libGLESv2 at link
// time (Android's and Mesa's export ES 3.1's entry points), with no headers
// or module map.

// swiftlint:disable identifier_name

typealias GLenum = UInt32
typealias GLuint = UInt32
typealias GLint = Int32
typealias GLsizei = Int32
typealias GLboolean = UInt8
typealias GLbitfield = UInt32
typealias GLfloat = Float
typealias GLintptr = Int
typealias GLsizeiptr = Int

// MARK: Objects

@_extern(c) func glGenBuffers(_ n: GLsizei, _ buffers: UnsafeMutablePointer<GLuint>)
@_extern(c) func glDeleteBuffers(_ n: GLsizei, _ buffers: UnsafePointer<GLuint>)
@_extern(c) func glBindBuffer(_ target: GLenum, _ buffer: GLuint)
@_extern(c) func glBindBufferRange(_ target: GLenum, _ index: GLuint, _ buffer: GLuint, _ offset: GLintptr, _ size: GLsizeiptr)
@_extern(c) func glBufferData(_ target: GLenum, _ size: GLsizeiptr, _ data: UnsafeRawPointer?, _ usage: GLenum)
@_extern(c) func glBufferSubData(_ target: GLenum, _ offset: GLintptr, _ size: GLsizeiptr, _ data: UnsafeRawPointer)
@_extern(c) func glCopyBufferSubData(_ read: GLenum, _ write: GLenum, _ readOffset: GLintptr, _ writeOffset: GLintptr, _ size: GLsizeiptr)
@_extern(c) func glMapBufferRange(_ target: GLenum, _ offset: GLintptr, _ length: GLsizeiptr, _ access: GLbitfield) -> UnsafeMutableRawPointer?
@_extern(c) func glUnmapBuffer(_ target: GLenum) -> GLboolean

@_extern(c) func glGenTextures(_ n: GLsizei, _ textures: UnsafeMutablePointer<GLuint>)
@_extern(c) func glDeleteTextures(_ n: GLsizei, _ textures: UnsafePointer<GLuint>)
@_extern(c) func glBindTexture(_ target: GLenum, _ texture: GLuint)
@_extern(c) func glActiveTexture(_ texture: GLenum)
@_extern(c) func glTexStorage2D(_ target: GLenum, _ levels: GLsizei, _ format: GLenum, _ width: GLsizei, _ height: GLsizei)
@_extern(c) func glTexStorage3D(_ target: GLenum, _ levels: GLsizei, _ format: GLenum, _ width: GLsizei, _ height: GLsizei, _ depth: GLsizei)
@_extern(c) func glTexStorage2DMultisample(_ target: GLenum, _ samples: GLsizei, _ format: GLenum, _ width: GLsizei, _ height: GLsizei, _ fixed: GLboolean)
@_extern(c) func glTexSubImage2D(
    _ target: GLenum, _ level: GLint, _ x: GLint, _ y: GLint, _ width: GLsizei, _ height: GLsizei, _ format: GLenum,
    _ type: GLenum, _ pixels: UnsafeRawPointer?)
@_extern(c) func glTexSubImage3D(
    _ target: GLenum, _ level: GLint, _ x: GLint, _ y: GLint, _ z: GLint, _ width: GLsizei, _ height: GLsizei,
    _ depth: GLsizei, _ format: GLenum, _ type: GLenum, _ pixels: UnsafeRawPointer?)
@_extern(c) func glTexParameteri(_ target: GLenum, _ name: GLenum, _ value: GLint)
@_extern(c) func glGenerateMipmap(_ target: GLenum)
@_extern(c) func glPixelStorei(_ name: GLenum, _ value: GLint)

@_extern(c) func glGenSamplers(_ n: GLsizei, _ samplers: UnsafeMutablePointer<GLuint>)
@_extern(c) func glDeleteSamplers(_ n: GLsizei, _ samplers: UnsafePointer<GLuint>)
@_extern(c) func glBindSampler(_ unit: GLuint, _ sampler: GLuint)
@_extern(c) func glSamplerParameteri(_ sampler: GLuint, _ name: GLenum, _ value: GLint)
@_extern(c) func glSamplerParameterf(_ sampler: GLuint, _ name: GLenum, _ value: GLfloat)

@_extern(c) func glGenFramebuffers(_ n: GLsizei, _ framebuffers: UnsafeMutablePointer<GLuint>)
@_extern(c) func glDeleteFramebuffers(_ n: GLsizei, _ framebuffers: UnsafePointer<GLuint>)
@_extern(c) func glBindFramebuffer(_ target: GLenum, _ framebuffer: GLuint)
@_extern(c) func glFramebufferTexture2D(_ target: GLenum, _ attachment: GLenum, _ textarget: GLenum, _ texture: GLuint, _ level: GLint)
@_extern(c) func glFramebufferTextureLayer(_ target: GLenum, _ attachment: GLenum, _ texture: GLuint, _ level: GLint, _ layer: GLint)
@_extern(c) func glCheckFramebufferStatus(_ target: GLenum) -> GLenum
@_extern(c) func glDrawBuffers(_ n: GLsizei, _ buffers: UnsafePointer<GLenum>)
@_extern(c) func glReadBuffer(_ source: GLenum)
@_extern(c) func glBlitFramebuffer(
    _ srcX0: GLint, _ srcY0: GLint, _ srcX1: GLint, _ srcY1: GLint, _ dstX0: GLint, _ dstY0: GLint, _ dstX1: GLint,
    _ dstY1: GLint, _ mask: GLbitfield, _ filter: GLenum)
@_extern(c) func glReadPixels(
    _ x: GLint, _ y: GLint, _ width: GLsizei, _ height: GLsizei, _ format: GLenum, _ type: GLenum,
    _ pixels: UnsafeMutableRawPointer?)
@_extern(c) func glCopyTexSubImage2D(
    _ target: GLenum, _ level: GLint, _ x: GLint, _ y: GLint, _ srcX: GLint, _ srcY: GLint, _ width: GLsizei,
    _ height: GLsizei)
@_extern(c) func glClearBufferfv(_ buffer: GLenum, _ drawBuffer: GLint, _ value: UnsafePointer<GLfloat>)
@_extern(c) func glClearBufferiv(_ buffer: GLenum, _ drawBuffer: GLint, _ value: UnsafePointer<GLint>)
@_extern(c) func glClearBufferuiv(_ buffer: GLenum, _ drawBuffer: GLint, _ value: UnsafePointer<GLuint>)
@_extern(c) func glClearBufferfi(_ buffer: GLenum, _ drawBuffer: GLint, _ depth: GLfloat, _ stencil: GLint)

@_extern(c) func glGenVertexArrays(_ n: GLsizei, _ arrays: UnsafeMutablePointer<GLuint>)
@_extern(c) func glBindVertexArray(_ array: GLuint)
@_extern(c) func glEnableVertexAttribArray(_ index: GLuint)
@_extern(c) func glVertexAttribPointer(
    _ index: GLuint, _ size: GLint, _ type: GLenum, _ normalized: GLboolean, _ stride: GLsizei, _ offset: UnsafeRawPointer?)
@_extern(c) func glVertexAttribIPointer(_ index: GLuint, _ size: GLint, _ type: GLenum, _ stride: GLsizei, _ offset: UnsafeRawPointer?)
@_extern(c) func glVertexAttribDivisor(_ index: GLuint, _ divisor: GLuint)

// MARK: Programs

@_extern(c) func glCreateShader(_ type: GLenum) -> GLuint
@_extern(c) func glShaderSource(
    _ shader: GLuint, _ count: GLsizei, _ strings: UnsafePointer<UnsafePointer<CChar>?>, _ lengths: UnsafePointer<GLint>?)
@_extern(c) func glCompileShader(_ shader: GLuint)
@_extern(c) func glGetShaderiv(_ shader: GLuint, _ name: GLenum, _ value: UnsafeMutablePointer<GLint>)
@_extern(c) func glGetShaderInfoLog(_ shader: GLuint, _ size: GLsizei, _ length: UnsafeMutablePointer<GLsizei>?, _ log: UnsafeMutablePointer<CChar>)
@_extern(c) func glDeleteShader(_ shader: GLuint)
@_extern(c) func glCreateProgram() -> GLuint
@_extern(c) func glAttachShader(_ program: GLuint, _ shader: GLuint)
@_extern(c) func glLinkProgram(_ program: GLuint)
@_extern(c) func glGetProgramiv(_ program: GLuint, _ name: GLenum, _ value: UnsafeMutablePointer<GLint>)
@_extern(c) func glGetProgramInfoLog(_ program: GLuint, _ size: GLsizei, _ length: UnsafeMutablePointer<GLsizei>?, _ log: UnsafeMutablePointer<CChar>)
@_extern(c) func glDeleteProgram(_ program: GLuint)
@_extern(c) func glUseProgram(_ program: GLuint)
@_extern(c) func glGetUniformLocation(_ program: GLuint, _ name: UnsafePointer<CChar>) -> GLint
@_extern(c) func glUniform3ui(_ location: GLint, _ x: GLuint, _ y: GLuint, _ z: GLuint)

// MARK: State and drawing

@_extern(c) func glEnable(_ capability: GLenum)
@_extern(c) func glDisable(_ capability: GLenum)
@_extern(c) func glViewport(_ x: GLint, _ y: GLint, _ width: GLsizei, _ height: GLsizei)
@_extern(c) func glDepthRangef(_ near: GLfloat, _ far: GLfloat)
@_extern(c) func glScissor(_ x: GLint, _ y: GLint, _ width: GLsizei, _ height: GLsizei)
@_extern(c) func glCullFace(_ mode: GLenum)
@_extern(c) func glFrontFace(_ mode: GLenum)
@_extern(c) func glDepthFunc(_ function: GLenum)
@_extern(c) func glDepthMask(_ flag: GLboolean)
@_extern(c) func glStencilFuncSeparate(_ face: GLenum, _ function: GLenum, _ reference: GLint, _ mask: GLuint)
@_extern(c) func glStencilOpSeparate(_ face: GLenum, _ fail: GLenum, _ depthFail: GLenum, _ pass: GLenum)
@_extern(c) func glStencilMaskSeparate(_ face: GLenum, _ mask: GLuint)
@_extern(c) func glBlendFuncSeparate(_ srcRGB: GLenum, _ dstRGB: GLenum, _ srcAlpha: GLenum, _ dstAlpha: GLenum)
@_extern(c) func glBlendEquationSeparate(_ rgb: GLenum, _ alpha: GLenum)
@_extern(c) func glBlendColor(_ red: GLfloat, _ green: GLfloat, _ blue: GLfloat, _ alpha: GLfloat)
@_extern(c) func glColorMask(_ red: GLboolean, _ green: GLboolean, _ blue: GLboolean, _ alpha: GLboolean)
@_extern(c) func glPolygonOffset(_ factor: GLfloat, _ units: GLfloat)
@_extern(c) func glDrawArraysInstanced(_ mode: GLenum, _ first: GLint, _ count: GLsizei, _ instances: GLsizei)
@_extern(c) func glDrawElementsInstanced(_ mode: GLenum, _ count: GLsizei, _ type: GLenum, _ offset: UnsafeRawPointer?, _ instances: GLsizei)

@_extern(c) func glDispatchCompute(_ x: GLuint, _ y: GLuint, _ z: GLuint)
@_extern(c) func glMemoryBarrier(_ barriers: GLbitfield)
@_extern(c) func glBindImageTexture(
    _ unit: GLuint, _ texture: GLuint, _ level: GLint, _ layered: GLboolean, _ layer: GLint, _ access: GLenum, _ format: GLenum)

@_extern(c) func glFinish()
@_extern(c) func glGetError() -> GLenum
@_extern(c) func glGetString(_ name: GLenum) -> UnsafePointer<UInt8>?
@_extern(c) func glGetIntegerv(_ name: GLenum, _ value: UnsafeMutablePointer<GLint>)
@_extern(c) func glGetIntegeri_v(_ name: GLenum, _ index: GLuint, _ value: UnsafeMutablePointer<GLint>)
@_extern(c) func glGetInteger64v(_ name: GLenum, _ value: UnsafeMutablePointer<Int64>)

// MARK: Constants

let GL_FALSE: GLboolean = 0
let GL_TRUE: GLboolean = 1
let GL_NONE: GLenum = 0

let GL_ARRAY_BUFFER: GLenum = 0x8892
let GL_ELEMENT_ARRAY_BUFFER: GLenum = 0x8893
let GL_COPY_READ_BUFFER: GLenum = 0x8F36
let GL_COPY_WRITE_BUFFER: GLenum = 0x8F37
let GL_PIXEL_PACK_BUFFER: GLenum = 0x88EB
let GL_PIXEL_UNPACK_BUFFER: GLenum = 0x88EC
let GL_SHADER_STORAGE_BUFFER: GLenum = 0x90D2
let GL_DYNAMIC_DRAW: GLenum = 0x88E8
let GL_MAP_READ_BIT: GLbitfield = 0x0001

let GL_TEXTURE_2D: GLenum = 0x0DE1
let GL_TEXTURE_3D: GLenum = 0x806F
let GL_TEXTURE_2D_ARRAY: GLenum = 0x8C1A
let GL_TEXTURE_CUBE_MAP: GLenum = 0x8513
let GL_TEXTURE_CUBE_MAP_POSITIVE_X: GLenum = 0x8515
let GL_TEXTURE_2D_MULTISAMPLE: GLenum = 0x9100
let GL_TEXTURE0: GLenum = 0x84C0
let GL_TEXTURE_MIN_FILTER: GLenum = 0x2801
let GL_TEXTURE_MAG_FILTER: GLenum = 0x2800
let GL_TEXTURE_WRAP_S: GLenum = 0x2802
let GL_TEXTURE_WRAP_T: GLenum = 0x2803
let GL_TEXTURE_WRAP_R: GLenum = 0x8072
let GL_TEXTURE_MIN_LOD: GLenum = 0x813A
let GL_TEXTURE_MAX_LOD: GLenum = 0x813B
let GL_TEXTURE_COMPARE_MODE: GLenum = 0x884C
let GL_TEXTURE_COMPARE_FUNC: GLenum = 0x884D
let GL_COMPARE_REF_TO_TEXTURE: GLint = 0x884E
let GL_NEAREST: GLint = 0x2600
let GL_LINEAR: GLint = 0x2601
let GL_NEAREST_MIPMAP_NEAREST: GLint = 0x2700
let GL_LINEAR_MIPMAP_NEAREST: GLint = 0x2701
let GL_NEAREST_MIPMAP_LINEAR: GLint = 0x2702
let GL_LINEAR_MIPMAP_LINEAR: GLint = 0x2703
let GL_CLAMP_TO_EDGE: GLint = 0x812F
let GL_REPEAT: GLint = 0x2901
let GL_MIRRORED_REPEAT: GLint = 0x8370
let GL_UNPACK_ROW_LENGTH: GLenum = 0x0CF2
let GL_UNPACK_IMAGE_HEIGHT: GLenum = 0x806E
let GL_UNPACK_ALIGNMENT: GLenum = 0x0CF5
let GL_PACK_ROW_LENGTH: GLenum = 0x0D02
let GL_PACK_ALIGNMENT: GLenum = 0x0D05

let GL_FRAMEBUFFER: GLenum = 0x8D40
let GL_READ_FRAMEBUFFER: GLenum = 0x8CA8
let GL_DRAW_FRAMEBUFFER: GLenum = 0x8CA9
let GL_COLOR_ATTACHMENT0: GLenum = 0x8CE0
let GL_DEPTH_ATTACHMENT: GLenum = 0x8D00
let GL_STENCIL_ATTACHMENT: GLenum = 0x8D20
let GL_DEPTH_STENCIL_ATTACHMENT: GLenum = 0x821A
let GL_FRAMEBUFFER_COMPLETE: GLenum = 0x8CD5
let GL_COLOR: GLenum = 0x1800
let GL_DEPTH: GLenum = 0x1801
let GL_STENCIL: GLenum = 0x1802
let GL_DEPTH_STENCIL: GLenum = 0x84F9
let GL_COLOR_BUFFER_BIT: GLbitfield = 0x4000
let GL_DEPTH_BUFFER_BIT: GLbitfield = 0x0100
let GL_STENCIL_BUFFER_BIT: GLbitfield = 0x0400

let GL_VERTEX_SHADER: GLenum = 0x8B31
let GL_FRAGMENT_SHADER: GLenum = 0x8B30
let GL_COMPUTE_SHADER: GLenum = 0x91B9
let GL_COMPILE_STATUS: GLenum = 0x8B81
let GL_LINK_STATUS: GLenum = 0x8B82

let GL_BLEND: GLenum = 0x0BE2
let GL_CULL_FACE: GLenum = 0x0B44
let GL_DEPTH_TEST: GLenum = 0x0B71
let GL_STENCIL_TEST: GLenum = 0x0B90
let GL_SCISSOR_TEST: GLenum = 0x0C11
let GL_POLYGON_OFFSET_FILL: GLenum = 0x8037
let GL_SAMPLE_ALPHA_TO_COVERAGE: GLenum = 0x809E
let GL_FRONT: GLenum = 0x0404
let GL_BACK: GLenum = 0x0405
let GL_CW: GLenum = 0x0900
let GL_CCW: GLenum = 0x0901

let GL_POINTS: GLenum = 0x0000
let GL_LINES: GLenum = 0x0001
let GL_LINE_STRIP: GLenum = 0x0003
let GL_TRIANGLES: GLenum = 0x0004
let GL_TRIANGLE_STRIP: GLenum = 0x0005

let GL_BYTE: GLenum = 0x1400
let GL_UNSIGNED_BYTE: GLenum = 0x1401
let GL_SHORT: GLenum = 0x1402
let GL_UNSIGNED_SHORT: GLenum = 0x1403
let GL_INT: GLenum = 0x1404
let GL_UNSIGNED_INT: GLenum = 0x1405
let GL_FLOAT: GLenum = 0x1406
let GL_HALF_FLOAT: GLenum = 0x140B
let GL_UNSIGNED_INT_2_10_10_10_REV: GLenum = 0x8368
let GL_UNSIGNED_INT_10F_11F_11F_REV: GLenum = 0x8C3B
let GL_UNSIGNED_INT_5_9_9_9_REV: GLenum = 0x8C3E
let GL_UNSIGNED_INT_24_8: GLenum = 0x84FA
let GL_FLOAT_32_UNSIGNED_INT_24_8_REV: GLenum = 0x8DAD

let GL_READ_ONLY: GLenum = 0x88B8
let GL_WRITE_ONLY: GLenum = 0x88B9
let GL_READ_WRITE: GLenum = 0x88BA
let GL_ALL_BARRIER_BITS: GLbitfield = 0xFFFF_FFFF

let GL_RENDERER: GLenum = 0x1F01
let GL_VERSION: GLenum = 0x1F02

// Limits (MetalCapabilities.openGLES31).
let GL_MAX_COLOR_TEXTURE_SAMPLES: GLenum = 0x910E
let GL_MAX_DEPTH_TEXTURE_SAMPLES: GLenum = 0x910F
let GL_MAX_SHADER_STORAGE_BLOCK_SIZE: GLenum = 0x90DE
let GL_SHADER_STORAGE_BUFFER_OFFSET_ALIGNMENT: GLenum = 0x90DF
let GL_MAX_VERTEX_SHADER_STORAGE_BLOCKS: GLenum = 0x90D6
let GL_MAX_FRAGMENT_SHADER_STORAGE_BLOCKS: GLenum = 0x90DA
let GL_MAX_COMPUTE_SHARED_MEMORY_SIZE: GLenum = 0x8262
let GL_MAX_COMPUTE_WORK_GROUP_INVOCATIONS: GLenum = 0x90EB
let GL_MAX_COMPUTE_WORK_GROUP_SIZE: GLenum = 0x91BF
