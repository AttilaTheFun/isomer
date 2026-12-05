// Metal's values (as the command stream carries their raw values) in
// OpenGL ES 3.1's terms: pixel formats, vertex formats, blending, depth and
// stencil, sampling, primitives.

/// A pixel format as GL stores and transfers it.
struct GLPixelFormat {
    var internalFormat: GLenum
    var format: GLenum
    var type: GLenum
    var bytesPerPixel: Int
    /// Metal's BGRA formats: stored as RGBA, their bytes swizzled on the way
    /// in and out (OpenGL ES has no BGRA in its core).
    var swapsRedAndBlue = false
    var isInteger = false
    var isDepth = false
    var isStencil = false

    /// The attachment a depth or stencil format takes.
    var attachment: GLenum {
        if isDepth && isStencil { return GL_DEPTH_STENCIL_ATTACHMENT }
        if isDepth { return GL_DEPTH_ATTACHMENT }
        if isStencil { return GL_STENCIL_ATTACHMENT }
        return GL_COLOR_ATTACHMENT0
    }
}

private let RED: GLenum = 0x1903, RED_INTEGER: GLenum = 0x8D94, RG: GLenum = 0x8227, RG_INTEGER: GLenum = 0x8228
private let RGBA: GLenum = 0x1908, RGBA_INTEGER: GLenum = 0x8D99, RGB: GLenum = 0x1907
private let DEPTH_COMPONENT: GLenum = 0x1902, STENCIL_INDEX: GLenum = 0x1901

/// MTLPixelFormat's raw value → GL's; nil for what OpenGL ES 3.1 lacks
/// (16-bit normalized formats, compressed formats).
func glPixelFormat(_ metal: Int32) -> GLPixelFormat? {
    switch metal {
    case 10: return GLPixelFormat(internalFormat: 0x8229, format: RED, type: GL_UNSIGNED_BYTE, bytesPerPixel: 1)
    case 12: return GLPixelFormat(internalFormat: 0x8F94, format: RED, type: GL_BYTE, bytesPerPixel: 1)
    case 13: return GLPixelFormat(internalFormat: 0x8232, format: RED_INTEGER, type: GL_UNSIGNED_BYTE, bytesPerPixel: 1, isInteger: true)
    case 14: return GLPixelFormat(internalFormat: 0x8231, format: RED_INTEGER, type: GL_BYTE, bytesPerPixel: 1, isInteger: true)
    case 23: return GLPixelFormat(internalFormat: 0x8234, format: RED_INTEGER, type: GL_UNSIGNED_SHORT, bytesPerPixel: 2, isInteger: true)
    case 24: return GLPixelFormat(internalFormat: 0x8233, format: RED_INTEGER, type: GL_SHORT, bytesPerPixel: 2, isInteger: true)
    case 25: return GLPixelFormat(internalFormat: 0x822D, format: RED, type: GL_HALF_FLOAT, bytesPerPixel: 2)
    case 30: return GLPixelFormat(internalFormat: 0x822B, format: RG, type: GL_UNSIGNED_BYTE, bytesPerPixel: 2)
    case 32: return GLPixelFormat(internalFormat: 0x8F95, format: RG, type: GL_BYTE, bytesPerPixel: 2)
    case 33: return GLPixelFormat(internalFormat: 0x8238, format: RG_INTEGER, type: GL_UNSIGNED_BYTE, bytesPerPixel: 2, isInteger: true)
    case 34: return GLPixelFormat(internalFormat: 0x8237, format: RG_INTEGER, type: GL_BYTE, bytesPerPixel: 2, isInteger: true)
    case 53: return GLPixelFormat(internalFormat: 0x8236, format: RED_INTEGER, type: GL_UNSIGNED_INT, bytesPerPixel: 4, isInteger: true)
    case 54: return GLPixelFormat(internalFormat: 0x8235, format: RED_INTEGER, type: GL_INT, bytesPerPixel: 4, isInteger: true)
    case 55: return GLPixelFormat(internalFormat: 0x822E, format: RED, type: GL_FLOAT, bytesPerPixel: 4)
    case 63: return GLPixelFormat(internalFormat: 0x823A, format: RG_INTEGER, type: GL_UNSIGNED_SHORT, bytesPerPixel: 4, isInteger: true)
    case 64: return GLPixelFormat(internalFormat: 0x8239, format: RG_INTEGER, type: GL_SHORT, bytesPerPixel: 4, isInteger: true)
    case 65: return GLPixelFormat(internalFormat: 0x822F, format: RG, type: GL_HALF_FLOAT, bytesPerPixel: 4)
    case 70: return GLPixelFormat(internalFormat: 0x8058, format: RGBA, type: GL_UNSIGNED_BYTE, bytesPerPixel: 4)
    case 71: return GLPixelFormat(internalFormat: 0x8C43, format: RGBA, type: GL_UNSIGNED_BYTE, bytesPerPixel: 4)
    case 72: return GLPixelFormat(internalFormat: 0x8F97, format: RGBA, type: GL_BYTE, bytesPerPixel: 4)
    case 73: return GLPixelFormat(internalFormat: 0x8D7C, format: RGBA_INTEGER, type: GL_UNSIGNED_BYTE, bytesPerPixel: 4, isInteger: true)
    case 74: return GLPixelFormat(internalFormat: 0x8D8E, format: RGBA_INTEGER, type: GL_BYTE, bytesPerPixel: 4, isInteger: true)
    case 80: return GLPixelFormat(internalFormat: 0x8058, format: RGBA, type: GL_UNSIGNED_BYTE, bytesPerPixel: 4, swapsRedAndBlue: true)
    case 81: return GLPixelFormat(internalFormat: 0x8C43, format: RGBA, type: GL_UNSIGNED_BYTE, bytesPerPixel: 4, swapsRedAndBlue: true)
    case 90: return GLPixelFormat(internalFormat: 0x8059, format: RGBA, type: GL_UNSIGNED_INT_2_10_10_10_REV, bytesPerPixel: 4)
    case 91: return GLPixelFormat(internalFormat: 0x906F, format: RGBA_INTEGER, type: GL_UNSIGNED_INT_2_10_10_10_REV, bytesPerPixel: 4, isInteger: true)
    case 92: return GLPixelFormat(internalFormat: 0x8C3A, format: RGB, type: GL_UNSIGNED_INT_10F_11F_11F_REV, bytesPerPixel: 4)
    case 93: return GLPixelFormat(internalFormat: 0x8C3D, format: RGB, type: GL_UNSIGNED_INT_5_9_9_9_REV, bytesPerPixel: 4)
    case 103: return GLPixelFormat(internalFormat: 0x823C, format: RG_INTEGER, type: GL_UNSIGNED_INT, bytesPerPixel: 8, isInteger: true)
    case 104: return GLPixelFormat(internalFormat: 0x823B, format: RG_INTEGER, type: GL_INT, bytesPerPixel: 8, isInteger: true)
    case 105: return GLPixelFormat(internalFormat: 0x8230, format: RG, type: GL_FLOAT, bytesPerPixel: 8)
    case 113: return GLPixelFormat(internalFormat: 0x8D76, format: RGBA_INTEGER, type: GL_UNSIGNED_SHORT, bytesPerPixel: 8, isInteger: true)
    case 114: return GLPixelFormat(internalFormat: 0x8D88, format: RGBA_INTEGER, type: GL_SHORT, bytesPerPixel: 8, isInteger: true)
    case 115: return GLPixelFormat(internalFormat: 0x881A, format: RGBA, type: GL_HALF_FLOAT, bytesPerPixel: 8)
    case 123: return GLPixelFormat(internalFormat: 0x8D70, format: RGBA_INTEGER, type: GL_UNSIGNED_INT, bytesPerPixel: 16, isInteger: true)
    case 124: return GLPixelFormat(internalFormat: 0x8D82, format: RGBA_INTEGER, type: GL_INT, bytesPerPixel: 16, isInteger: true)
    case 125: return GLPixelFormat(internalFormat: 0x8814, format: RGBA, type: GL_FLOAT, bytesPerPixel: 16)
    case 250: return GLPixelFormat(internalFormat: 0x81A5, format: DEPTH_COMPONENT, type: GL_UNSIGNED_SHORT, bytesPerPixel: 2, isDepth: true)
    case 252: return GLPixelFormat(internalFormat: 0x8CAC, format: DEPTH_COMPONENT, type: GL_FLOAT, bytesPerPixel: 4, isDepth: true)
    case 253: return GLPixelFormat(internalFormat: 0x8D48, format: STENCIL_INDEX, type: GL_UNSIGNED_BYTE, bytesPerPixel: 1, isStencil: true)
    case 255: return GLPixelFormat(internalFormat: 0x88F0, format: GL_DEPTH_STENCIL, type: GL_UNSIGNED_INT_24_8, bytesPerPixel: 4, isDepth: true, isStencil: true)
    case 260: return GLPixelFormat(internalFormat: 0x8CAD, format: GL_DEPTH_STENCIL, type: GL_FLOAT_32_UNSIGNED_INT_24_8_REV, bytesPerPixel: 8, isDepth: true, isStencil: true)
    default: return nil
    }
}

/// A vertex attribute's format: components, type, normalized, and whether
/// the shader reads it as an integer (glVertexAttribIPointer).
struct GLVertexFormat {
    var size: GLint
    var type: GLenum
    var normalized: Bool
    var integer: Bool
}

/// MTLVertexFormat's raw value → GL's; nil for BGRA's (not in OpenGL ES).
func glVertexFormat(_ metal: Int) -> GLVertexFormat? {
    let UB = GL_UNSIGNED_BYTE, B = GL_BYTE, US = GL_UNSIGNED_SHORT, S = GL_SHORT
    switch metal {
    case 1, 2, 3: return GLVertexFormat(size: GLint(metal + 1), type: UB, normalized: false, integer: true)
    case 4, 5, 6: return GLVertexFormat(size: GLint(metal - 2), type: B, normalized: false, integer: true)
    case 7, 8, 9: return GLVertexFormat(size: GLint(metal - 5), type: UB, normalized: true, integer: false)
    case 10, 11, 12: return GLVertexFormat(size: GLint(metal - 8), type: B, normalized: true, integer: false)
    case 13, 14, 15: return GLVertexFormat(size: GLint(metal - 11), type: US, normalized: false, integer: true)
    case 16, 17, 18: return GLVertexFormat(size: GLint(metal - 14), type: S, normalized: false, integer: true)
    case 19, 20, 21: return GLVertexFormat(size: GLint(metal - 17), type: US, normalized: true, integer: false)
    case 22, 23, 24: return GLVertexFormat(size: GLint(metal - 20), type: S, normalized: true, integer: false)
    case 25, 26, 27: return GLVertexFormat(size: GLint(metal - 23), type: GL_HALF_FLOAT, normalized: false, integer: false)
    case 28, 29, 30, 31: return GLVertexFormat(size: GLint(metal - 27), type: GL_FLOAT, normalized: false, integer: false)
    case 32, 33, 34, 35: return GLVertexFormat(size: GLint(metal - 31), type: GL_INT, normalized: false, integer: true)
    case 36, 37, 38, 39: return GLVertexFormat(size: GLint(metal - 35), type: GL_UNSIGNED_INT, normalized: false, integer: true)
    case 41: return GLVertexFormat(size: 4, type: GL_UNSIGNED_INT_2_10_10_10_REV, normalized: true, integer: false)
    case 45: return GLVertexFormat(size: 1, type: UB, normalized: false, integer: true)
    case 46: return GLVertexFormat(size: 1, type: B, normalized: false, integer: true)
    case 47: return GLVertexFormat(size: 1, type: UB, normalized: true, integer: false)
    case 48: return GLVertexFormat(size: 1, type: B, normalized: true, integer: false)
    case 49: return GLVertexFormat(size: 1, type: US, normalized: false, integer: true)
    case 50: return GLVertexFormat(size: 1, type: S, normalized: false, integer: true)
    case 51: return GLVertexFormat(size: 1, type: US, normalized: true, integer: false)
    case 52: return GLVertexFormat(size: 1, type: S, normalized: true, integer: false)
    case 53: return GLVertexFormat(size: 1, type: GL_HALF_FLOAT, normalized: false, integer: false)
    default: return nil
    }
}

/// MTLBlendFactor's raw value → GL's (dual-source factors: zero, as
/// OpenGL ES 3.1 has none).
func glBlendFactor(_ metal: Int) -> GLenum {
    let factors: [GLenum] = [
        0, 1, 0x0300, 0x0301, 0x0302, 0x0303, 0x0306, 0x0307, 0x0304, 0x0305, 0x0308, 0x8001, 0x8002, 0x8003, 0x8004,
    ]
    return metal >= 0 && metal < factors.count ? factors[metal] : 0
}

/// MTLBlendOperation's raw value → GL's.
func glBlendOperation(_ metal: Int) -> GLenum {
    [0x8006, 0x800A, 0x800B, 0x8007, 0x8008][max(0, min(metal, 4))]
}

/// MTLCompareFunction's raw value → GL's (in the same order).
func glCompare(_ metal: Int32) -> GLenum {
    0x0200 + GLenum(max(0, min(metal, 7)))
}

/// MTLStencilOperation's raw value → GL's.
func glStencilOperation(_ metal: Int32) -> GLenum {
    [0x1E00, 0, 0x1E01, 0x1E02, 0x1E03, 0x150A, 0x8507, 0x8508][Int(max(0, min(metal, 7)))]
}

/// MTLPrimitiveType's raw value → GL's.
func glPrimitive(_ metal: Int32) -> GLenum {
    [GL_POINTS, GL_LINES, GL_LINE_STRIP, GL_TRIANGLES, GL_TRIANGLE_STRIP][Int(max(0, min(metal, 4)))]
}

/// MTLSamplerAddressMode's raw value → GL's wrap (clamping to zero or a
/// border color clamps to the edge: OpenGL ES 3.1 has no border).
func glWrap(_ metal: Int32) -> GLint {
    switch metal {
    case 2: return GL_REPEAT
    case 1, 3: return GL_MIRRORED_REPEAT
    default: return GL_CLAMP_TO_EDGE
    }
}

/// An inline sampler's WebGPU-named address mode → GL's wrap.
func glWrap(named name: String) -> GLint {
    switch name {
    case "repeat": return GL_REPEAT
    case "mirror-repeat": return GL_MIRRORED_REPEAT
    default: return GL_CLAMP_TO_EDGE
    }
}

/// A minification filter from Metal's min and mip filters (0 not
/// mipmapped, 1 nearest, 2 linear).
func glMinFilter(min: Int32, mip: Int32) -> GLint {
    switch (min, mip) {
    case (0, 1): return GL_NEAREST_MIPMAP_NEAREST
    case (1, 1): return GL_LINEAR_MIPMAP_NEAREST
    case (0, 2): return GL_NEAREST_MIPMAP_LINEAR
    case (1, 2): return GL_LINEAR_MIPMAP_LINEAR
    case (1, _): return GL_LINEAR
    default: return GL_NEAREST
    }
}

/// WebGPU's compare function names (an inline sampler's) → GL's.
func glCompare(named name: String) -> GLenum {
    let names = ["never", "less", "equal", "less-equal", "greater", "not-equal", "greater-equal", "always"]
    return 0x0200 + GLenum(names.firstIndex(of: name) ?? 7)
}
