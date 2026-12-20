// Run fxc bytecode and runtime-compiled HLSL on D3D11's software device. A shader
// can compile in isolation even when its stage signature or slots are wrong.
#define NOMINMAX
#include <d3d11.h>
#include <wrl/client.h>
#include "metal/d3d11/native/Buffers.h"
#include "metal/d3d11/native/Executor.h"
#include "metal/d3d11/native/Shaders.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iterator>
#include <vector>

using Microsoft::WRL::ComPtr;
using isomer::d3d11::Shader;

namespace {
constexpr UINT size = 32;

void Check(HRESULT hr, const char* operation) {
  if (FAILED(hr)) {
    std::fprintf(stderr, "%s failed: HRESULT 0x%08lx\n", operation, static_cast<unsigned long>(hr));
    std::exit(1);
  }
}

std::vector<char> ReadShader(const char* path) {
  std::ifstream input(path, std::ios::binary);
  std::vector<char> bytes((std::istreambuf_iterator<char>(input)), std::istreambuf_iterator<char>());
  if (bytes.empty()) {
    std::fprintf(stderr, "No shader at %s\n", path);
    std::exit(1);
  }
  return bytes;
}

struct Fixture {
  ComPtr<ID3D11Device> device;
  ComPtr<ID3D11DeviceContext> context;
  bool compileSource = false;

  void Bind(const char* path, Shader::Stage stage) {
    const auto bytes = ReadShader(path);
    Shader shader;
    Check(compileSource
              ? shader.Compile(device.Get(), stage, bytes.data(), bytes.size(), path)
              : shader.Load(device.Get(), stage, bytes.data(), bytes.size()),
          path);
    shader.Bind(context.Get());
  }

  template <size_t N>
  void Draw(const char* vsPath, const char* psPath, const float (&vertices)[N], UINT stride) {
    Bind(vsPath, Shader::Stage::Vertex);
    Bind(psPath, Shader::Stage::Fragment);

    // The translated vertex shader pulls scalar floats at t0 using SV_VertexID.
    float arena[N + 3] = {};
    std::memcpy(arena + 3, vertices, sizeof(vertices));
    isomer::d3d11::FloatBuffer buffer;
    Check(buffer.Upload(device.Get(), arena, sizeof(arena)), "vertex buffer");
    ComPtr<ID3D11ShaderResourceView> srv;
    if (buffer.View(13, &srv) != E_INVALIDARG ||
        buffer.View(sizeof(arena), &srv) != E_INVALIDARG)
      Check(E_FAIL, "invalid vertex offset accepted");
    Check(buffer.View(12, &srv), "vertex SRV");
    context->VSSetShaderResources(0, 1, srv.GetAddressOf());
    context->Draw(static_cast<UINT>(N) / stride, 0);
  }
};

bool Pixel(const D3D11_MAPPED_SUBRESOURCE& image, UINT x, UINT y,
           int r, int g, int b, int a, const char* label, int rgbTolerance = 0) {
  const auto* bgra = static_cast<const unsigned char*>(image.pData) + y * image.RowPitch + 4 * x;
  if (std::abs(bgra[2] - r) <= rgbTolerance && std::abs(bgra[1] - g) <= rgbTolerance &&
      std::abs(bgra[0] - b) <= rgbTolerance && bgra[3] == a) return true;
  std::fprintf(stderr, "%s (%u,%u): RGBA %d,%d,%d,%d expected %d,%d,%d,%d\n",
               label, x, y, bgra[2], bgra[1], bgra[0], bgra[3], r, g, b, a);
  return false;
}
}  // namespace

bool Run(char** argv, bool compileSource) {
  Fixture gpu;
  gpu.compileSource = compileSource;
  std::fprintf(stderr, "D3D11 WARP: %s\n", compileSource ? "runtime HLSL" : "fxc bytecode");
  const D3D_FEATURE_LEVEL level = D3D_FEATURE_LEVEL_11_0;
  Check(D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_WARP, nullptr, 0, &level, 1,
                          D3D11_SDK_VERSION, &gpu.device, nullptr, &gpu.context), "WARP device");
  auto* device = gpu.device.Get();
  auto* context = gpu.context.Get();
  D3D11_TEXTURE2D_DESC desc = {};
  desc.Width = desc.Height = size;
  desc.MipLevels = desc.ArraySize = desc.SampleDesc.Count = 1;
  desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
  desc.BindFlags = D3D11_BIND_RENDER_TARGET;
  ComPtr<ID3D11Texture2D> target;
  ComPtr<ID3D11RenderTargetView> rtv;
  Check(device->CreateTexture2D(&desc, nullptr, &target), "target");
  Check(device->CreateRenderTargetView(target.Get(), nullptr, &rtv), "target view");
  context->OMSetRenderTargets(1, rtv.GetAddressOf(), nullptr);
  const float clear[] = {0, 0, 0, 0};
  context->ClearRenderTargetView(rtv.Get(), clear);
  const D3D11_VIEWPORT viewport = {0, 0, size, size, 0, 1};
  context->RSSetViewports(1, &viewport);
  context->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);

  const float transform[] = {2.f / size, 0, 0, 0, 0, -2.f / size, 0, 0,
                             0, 0, 0, 0, -1, 1, 0, 1};
  BYTE arena[256 + sizeof(transform)] = {};
  std::memcpy(arena + 256, transform, sizeof(transform));
  ComPtr<ID3D11Buffer> constants;
  using isomer::d3d11::ConstantSlice;
  if (ConstantSlice(device, arena, sizeof(arena), 16, sizeof(transform), &constants) != E_INVALIDARG ||
      ConstantSlice(device, arena, sizeof(arena) - 1, 256, sizeof(transform), &constants) != E_INVALIDARG)
    Check(E_FAIL, "invalid constant slice accepted");
  Check(ConstantSlice(device, arena, sizeof(arena), 256, sizeof(transform), &constants), "transform");
  context->VSSetConstantBuffers(1, 1, constants.GetAddressOf());

  D3D11_TEXTURE2D_DESC source = desc;
  source.Width = source.Height = 2;
  source.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
  source.BindFlags = D3D11_BIND_SHADER_RESOURCE;
  const unsigned char rgba[] = {0,0,255,255, 255,255,0,255, 255,0,255,255, 0,255,255,255};
  D3D11_SUBRESOURCE_DATA texels = {rgba, 8, 0};
  ComPtr<ID3D11Texture2D> texture;
  ComPtr<ID3D11ShaderResourceView> srv;
  Check(device->CreateTexture2D(&source, &texels, &texture), "texture");
  Check(device->CreateShaderResourceView(texture.Get(), nullptr, &srv), "texture SRV");
  context->PSSetShaderResources(32, 1, srv.GetAddressOf());
  D3D11_SAMPLER_DESC sampling = {};
  sampling.Filter = D3D11_FILTER_MIN_MAG_MIP_LINEAR;
  sampling.AddressU = sampling.AddressV = sampling.AddressW = D3D11_TEXTURE_ADDRESS_CLAMP;
  sampling.ComparisonFunc = D3D11_COMPARISON_NEVER;
  sampling.MaxAnisotropy = 1;
  ComPtr<ID3D11SamplerState> sampler;
  Check(device->CreateSamplerState(&sampling, &sampler), "sampler");
  context->PSSetSamplers(0, 1, sampler.GetAddressOf());

  const float textured[] = {0,0,0,0, 16,0,1,0, 0,16,0,1, 16,0,1,0, 16,16,1,1, 0,16,0,1};
  const float color[] = {16,0,1,0,0,1, 32,0,1,0,0,1, 16,16,1,0,0,1};
  // position, local offset, half size, radius, border, straight RGBA.
  const float rect[] = {
       0, 16, -8, -8, 8, 8, 6, 0, 0, 1, 0, 1,
      16, 16,  8, -8, 8, 8, 6, 0, 0, 1, 0, 1,
       0, 32, -8,  8, 8, 8, 6, 0, 0, 1, 0, 1,
      16, 16,  8, -8, 8, 8, 6, 0, 0, 1, 0, 1,
      16, 32,  8,  8, 8, 8, 6, 0, 0, 1, 0, 1,
       0, 32, -8,  8, 8, 8, 6, 0, 0, 1, 0, 1,
  };
  gpu.Draw(argv[1], argv[2], textured, 4);
  gpu.Draw(argv[3], argv[4], color, 6);
  gpu.Draw(argv[5], argv[6], rect, 12);

  context->OMSetRenderTargets(0, nullptr, nullptr);
  desc.Usage = D3D11_USAGE_STAGING;
  desc.BindFlags = 0;
  desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
  ComPtr<ID3D11Texture2D> staging;
  Check(device->CreateTexture2D(&desc, nullptr, &staging), "staging texture");
  context->CopyResource(staging.Get(), target.Get());
  D3D11_MAPPED_SUBRESOURCE image = {};
  Check(context->Map(staging.Get(), 0, D3D11_MAP_READ, 0, &image), "readback");
  bool ok = Pixel(image, 1, 1, 0, 0, 255, 255, "texture top left");
  // At x = 7.5 the two top texels mix with a right weight of 7/16.
  // WARP returned 111 for 255 * 7/16, which rounds to 112. Only the
  // interpolated RGB channels may differ by one UNORM step.
  ok &= Pixel(image, 7, 1, 112, 112, 143, 255, "linear sampler", 1);
  ok &= Pixel(image, 14, 14, 0, 255, 255, 255, "texture bottom right");
  ok &= Pixel(image, 19, 3, 255, 0, 0, 255, "color triangle");
  ok &= Pixel(image, 8, 24, 0, 255, 0, 255, "rectangle interior");
  // No blending: the shader writes green even where its SDF coverage is zero.
  ok &= Pixel(image, 0, 16, 0, 255, 0, 0, "rounded corner");
  ok &= Pixel(image, 30, 30, 0, 0, 0, 0, "clear");
  context->Unmap(staging.Get(), 0);
  if (ok) std::printf("D3D11 WARP (%s): six translated renderer shaders passed pixel checks\n",
                      compileSource ? "runtime HLSL" : "fxc bytecode");
  return ok;
}

// Run the native executor on an unshown HWND. Its first frame is larger
// than the window so the first presentation also exercises ResizeBuffers.
bool RunExecutor(char** paths) {
  HWND window = CreateWindowW(L"STATIC", L"", WS_POPUP, 0, 0, 16, 16,
                              nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
  if (!window) Check(E_FAIL, "test window");
  auto* d = iso_d3d_create(window, 1);
  if (!d) Check(E_FAIL, "executor WARP swapchain");
  for (int i = 0; i < 4; ++i) {
    const auto bytes = ReadShader(paths[i]);
    Check(iso_d3d_shader(d, i, i % 2, bytes.data(), int(bytes.size())), paths[i]);
  }
  Check(iso_d3d_pipeline(d, 4, 0, 1, 1), "premultiplied pipeline");
  Check(iso_d3d_pipeline(d, 5, 2, 3, 4), "straight pipeline");
  for (int i = 0; i < 4; ++i) iso_d3d_destroy(d, i);
  Check(iso_d3d_texture(d, 6, 32, 32, 80), "BGRA target");
  Check(iso_d3d_texture(d, 7, 1, 1, 70), "RGBA source");
  const BYTE texel[] = {0, 128, 0, 128};
  if (SUCCEEDED(iso_d3d_write(d, 7, 0, 0, 1, 1, 4, texel, 3)))
    Check(E_FAIL, "short texture upload accepted");
  Check(iso_d3d_write(d, 7, 0, 0, 1, 1, 4, texel, 4), "upload");
  const float matrix[] = {1.f/16,0,0,0, 0,-1.f/16,0,0, 0,0,0,0, -1,1,0,1};
  const float vertices[] = {0,0,0,0, 32,0,1,0, 0,32,0,1,
                            0,0,1,0,0,0.5f, 32,0,1,0,0,0.5f, 0,32,1,0,0,0.5f};
  Check(iso_d3d_buffer(d, -2, vertices, sizeof(vertices)), "inline vertices");
  Check(iso_d3d_begin(d, 6, 32, 32, 1, 0, 0, 1, 1), "pass");
  for (int i = 0; i < 2; ++i) {
    Check(iso_d3d_use(d, 4 + i), "pipeline");
    Check(iso_d3d_constant(d, 0, 1, matrix, sizeof(matrix)), "transform");
    Check(iso_d3d_storage(d, 0, 0, -2, i * 48), "vertex slice");
    if (!i) {
      Check(iso_d3d_sample(d, 1, 32, 7), "sampled texture");
      Check(iso_d3d_sampler(d, 1, 0), "linear sampler");
    }
    iso_d3d_scissor(d, i * 8, 0, (i + 1) * 8, 32);
    iso_d3d_draw(d, 0, 3, 1, 0);
  }
  iso_d3d_end(d);
  BYTE pixels[32 * 32 * 4] = {};
  Check(iso_d3d_read(d, 6, pixels, sizeof(pixels)), "executor readback");
  D3D11_MAPPED_SUBRESOURCE image = {pixels, 32 * 4, 0};
  bool ok = Pixel(image, 2, 2, 0, 128, 127, 255, "premultiplied green");
  ok &= Pixel(image, 10, 2, 128, 0, 127, 255, "straight red", 1);
  ok &= Pixel(image, 18, 2, 0, 0, 255, 255, "scissor");
  Check(iso_d3d_present(d, 6), "resized present");
  Check(iso_d3d_present(d, 6), "second present");
  iso_d3d_release(d);
  DestroyWindow(window);
  return ok;
}

int main(int argc, char** argv) {
  if (argc != 13) return 2;
  // Separate devices and targets prevent the first run masking a missing
  // state change or draw in the second.
  bool ok = Run(argv, false);
  ok &= Run(argv + 6, true);
  ok &= RunExecutor(argv + 7);
  return ok ? 0 : 1;
}
