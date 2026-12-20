// The OpenGL ES 2 backend: Swift calls GL directly (see GLES.swift) on the
// host's GL thread. The host owns the EGL surface/context (an Android
// GLSurfaceView); this backend owns programs, textures, and draws.
//
// Threading contract: every call happens on the GL thread with the context
// current. A new context gets a fresh instance and fresh texture handles.

private let texturedVertexShader = """
attribute vec2 pos;
attribute vec2 uv;
uniform mat4 transform;
varying vec2 vUV;
void main() {
    gl_Position = transform * vec4(pos, 0.0, 1.0);
    vUV = uv;
}
"""

private let texturedFragmentShader = """
precision mediump float;
varying vec2 vUV;
uniform sampler2D tex;
void main() { gl_FragColor = texture2D(tex, vUV); }
"""

private let colorVertexShader = """
attribute vec2 pos;
attribute vec4 color;
uniform mat4 transform;
varying vec4 vColor;
void main() {
    gl_Position = transform * vec4(pos, 0.0, 1.0);
    vColor = color;
}
"""

private let colorFragmentShader = """
precision mediump float;
varying vec4 vColor;
void main() { gl_FragColor = vColor; }
"""

// The SDF rounded-rect program consumes expandRectInstances vertices
// (stride 12); attributes pack as pos(2)+local(2)+halfSize(2) then
// radius+border(2)+color(4).
private let rectVertexShader = """
attribute vec2 pos;
attribute vec2 localPos;
attribute vec2 halfSize;
attribute vec2 radiusBorder;
attribute vec4 color;
uniform mat4 transform;
varying vec2 vLocal;
varying vec2 vHalfSize;
varying vec2 vRadiusBorder;
varying vec4 vColor;
void main() {
    gl_Position = transform * vec4(pos, 0.0, 1.0);
    vLocal = localPos;
    vHalfSize = halfSize;
    vRadiusBorder = radiusBorder;
    vColor = color;
}
"""

private let rectFragmentShader = """
precision mediump float;
varying vec2 vLocal;
varying vec2 vHalfSize;
varying vec2 vRadiusBorder;
varying vec4 vColor;
float sdRoundBox(vec2 p, vec2 b, float r) {
    vec2 q = abs(p) - b + vec2(r);
    return length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - r;
}
void main() {
    float r = min(vRadiusBorder.x, min(vHalfSize.x, vHalfSize.y));
    float d = sdRoundBox(vLocal, vHalfSize, r);
    float alpha;
    if (vRadiusBorder.y > 0.0) {
        alpha = 1.0 - smoothstep(-0.75, 0.75, abs(d) - vRadiusBorder.y * 0.5);
    } else {
        alpha = 1.0 - smoothstep(-0.75, 0.75, d);
    }
    gl_FragColor = vec4(vColor.rgb, vColor.a * alpha);
}
"""

private struct GLProgram {
    var program: UInt32 = 0
    var position: Int32 = 0
    var attribute1: Int32 = 0 // uv or color
    var transform: Int32 = 0
}

private struct GLRectProgram {
    var program: UInt32 = 0
    var position: Int32 = 0
    var local: Int32 = 0
    var halfSize: Int32 = 0
    var radiusBorder: Int32 = 0
    var color: Int32 = 0
    var transform: Int32 = 0
}

package final class GLES2Drawing {
    package init() {}
    private var surfaceHeightPx: Int32 = 0
    private var textured = GLProgram()
    private var color = GLProgram()
    private var rect = GLRectProgram()
    private var programsReady = false

    package func makeTexture(width: Int, height: Int, rgba: [UInt8]) -> UInt32 {
        guard width > 0, height > 0, width <= 16384, height <= 16384,
              rgba.count >= width * height * 4 else { return 0 }
        var handle: UInt32 = 0
        glGenTextures(1, &handle)
        glBindTexture(GL_TEXTURE_2D, handle)
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR)
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR)
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE)
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE)
        rgba.withUnsafeBytes { bytes in
            glTexImage2D(
                GL_TEXTURE_2D, 0, Int32(GL_RGBA), Int32(width), Int32(height),
                0, GL_RGBA, GL_UNSIGNED_BYTE, bytes.baseAddress)
        }
        return handle
    }

    package func destroyTexture(_ texture: UInt32) {
        var handle = texture
        glDeleteTextures(1, &handle)
    }

    package func beginFrame(width: Int32, height: Int32, red: Float, green: Float, blue: Float, alpha: Float) {
        ensurePrograms()
        surfaceHeightPx = height
        glDisable(GL_SCISSOR_TEST)
        glViewport(0, 0, width, height)
        glClearColor(red, green, blue, alpha)
        glClear(GL_COLOR_BUFFER_BIT)
    }

    package func setScissor(x: Int32, y: Int32, width: Int32, height: Int32) {
        glEnable(GL_SCISSOR_TEST)
        glScissor(x, surfaceHeightPx - y - height, width, height)
    }

    package func clearScissor() { glDisable(GL_SCISSOR_TEST) }
    private func ensurePrograms() {
        guard !programsReady else { return }
        textured = buildProgram(
            vertex: texturedVertexShader,
            fragment: texturedFragmentShader,
            attribute1: "uv"
        )
        color = buildProgram(
            vertex: colorVertexShader,
            fragment: colorFragmentShader,
            attribute1: "color"
        )
        rect = buildRectProgram()
        programsReady = true
    }

    private func buildProgram(vertex: String, fragment: String, attribute1: String) -> GLProgram {
        func compile(_ type: UInt32, _ source: String) -> UInt32 {
            let shader = glCreateShader(type)
            source.withCString { cString in
                var pointer: UnsafePointer<CChar>? = cString
                withUnsafePointer(to: &pointer) { pointers in
                    glShaderSource(shader, 1, pointers, nil)
                }
            }
            glCompileShader(shader)
            return shader
        }
        var result = GLProgram()
        result.program = glCreateProgram()
        glAttachShader(result.program, compile(GL_VERTEX_SHADER, vertex))
        glAttachShader(result.program, compile(GL_FRAGMENT_SHADER, fragment))
        glLinkProgram(result.program)
        result.position = "pos".withCString { glGetAttribLocation(result.program, $0) }
        result.attribute1 = attribute1.withCString { glGetAttribLocation(result.program, $0) }
        result.transform = "transform".withCString { glGetUniformLocation(result.program, $0) }
        return result
    }

    private func buildRectProgram() -> GLRectProgram {
        let base = buildProgram(
            vertex: rectVertexShader,
            fragment: rectFragmentShader,
            attribute1: "color"
        )
        var result = GLRectProgram()
        result.program = base.program
        result.position = base.position
        result.color = base.attribute1
        result.transform = base.transform
        result.local = "localPos".withCString { glGetAttribLocation(base.program, $0) }
        result.halfSize = "halfSize".withCString { glGetAttribLocation(base.program, $0) }
        result.radiusBorder = "radiusBorder".withCString { glGetAttribLocation(base.program, $0) }
        return result
    }

    // MARK: - Draws (invoked by the pass)

    package func drawTextured(vertices: [Float], texture: UInt32, transform: [Float]) {
        guard vertices.count >= 12, texture != 0 else { return }
        // Premultiplied-alpha blending (opaque content unaffected).
        glEnable(GL_BLEND)
        glBlendFuncSeparate(GL_ONE, GL_ONE_MINUS_SRC_ALPHA, GL_ONE, GL_ONE_MINUS_SRC_ALPHA)
        glUseProgram(textured.program)
        transform.withUnsafeBufferPointer { matrix in
            glUniformMatrix4fv(textured.transform, 1, 0, matrix.baseAddress!)
        }
        glActiveTexture(GL_TEXTURE0)
        glBindTexture(GL_TEXTURE_2D, texture)
        drawTriangles(program: textured, vertices: vertices, stride: 4, attribute1Size: 2)
        glDisable(GL_BLEND)
    }

    package func drawColor(vertices: [Float], transform: [Float]) {
        guard vertices.count >= 18 else { return }
        glEnable(GL_BLEND)
        glBlendFuncSeparate(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA, GL_ONE, GL_ONE_MINUS_SRC_ALPHA)
        glUseProgram(color.program)
        transform.withUnsafeBufferPointer { matrix in
            glUniformMatrix4fv(color.transform, 1, 0, matrix.baseAddress!)
        }
        drawTriangles(program: color, vertices: vertices, stride: 6, attribute1Size: 4)
        glDisable(GL_BLEND)
    }

    package func drawRects(vertices: [Float], transform: [Float]) {
        guard !vertices.isEmpty else { return }
        glEnable(GL_BLEND)
        glBlendFuncSeparate(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA, GL_ONE, GL_ONE_MINUS_SRC_ALPHA)
        glUseProgram(rect.program)
        transform.withUnsafeBufferPointer { matrix in
            glUniformMatrix4fv(rect.transform, 1, 0, matrix.baseAddress!)
        }
        let byteStride: Int32 = 12 * 4
        vertices.withUnsafeBufferPointer { buffer in
            let base = UnsafeRawPointer(buffer.baseAddress!)
            let attributes: [(Int32, Int32, Int)] = [
                (rect.position, 2, 0), (rect.local, 2, 2), (rect.halfSize, 2, 4),
                (rect.radiusBorder, 2, 6), (rect.color, 4, 8),
            ]
            for (location, size, offset) in attributes {
                glEnableVertexAttribArray(UInt32(location))
                glVertexAttribPointer(UInt32(location), size, GL_FLOAT, 0, byteStride, base + offset * 4)
            }
            glDrawArrays(GL_TRIANGLES, 0, Int32(vertices.count / 12))
            for (location, _, _) in attributes {
                glDisableVertexAttribArray(UInt32(location))
            }
        }
        glDisable(GL_BLEND)
    }

    private func drawTriangles(program: GLProgram, vertices: [Float], stride: Int, attribute1Size: Int) {
        let byteStride = Int32(stride * MemoryLayout<Float>.size)
        vertices.withUnsafeBufferPointer { buffer in
            let base = UnsafeRawPointer(buffer.baseAddress!)
            glEnableVertexAttribArray(UInt32(program.position))
            glEnableVertexAttribArray(UInt32(program.attribute1))
            glVertexAttribPointer(UInt32(program.position), 2, GL_FLOAT, 0, byteStride, base)
            glVertexAttribPointer(
                UInt32(program.attribute1), Int32(attribute1Size), GL_FLOAT, 0, byteStride,
                base + 2 * MemoryLayout<Float>.size)
            glDrawArrays(GL_TRIANGLES, 0, Int32(vertices.count / stride))
            glDisableVertexAttribArray(UInt32(program.position))
            glDisableVertexAttribArray(UInt32(program.attribute1))
        }
    }
}
