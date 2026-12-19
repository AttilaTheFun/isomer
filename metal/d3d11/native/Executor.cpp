// D3D11 immediate context for the MetalRenderer subset. Swift owns the
// command reader, reflection and CPU shadow bytes. This object owns COM.
#define NOMINMAX
#include "metal/d3d11/native/Executor.h"
#include "metal/d3d11/native/Buffers.h"
#include "metal/d3d11/native/Shaders.h"
#include <cstring>
#include <memory>
#include <unordered_map>

using Microsoft::WRL::ComPtr;
using isomer::d3d11::Shader;

struct Texture {
  ComPtr<ID3D11Texture2D> image;
  ComPtr<ID3D11ShaderResourceView> view;
  ComPtr<ID3D11RenderTargetView> target;
  int width = 0, height = 0;
};

struct Pipeline {
  Shader vertex, fragment;
  ComPtr<ID3D11BlendState> blend;
};

struct IsoD3D {
  ComPtr<ID3D11Device> device;
  ComPtr<ID3D11DeviceContext> context;
  ComPtr<IDXGISwapChain> chain;
  ComPtr<ID3D11RasterizerState> raster;
  ComPtr<ID3D11SamplerState> linear;
  ComPtr<ID3D11Buffer> constants[2][14];
  std::unordered_map<int, Shader> shaders;
  std::unordered_map<int, Pipeline> pipelines;
  std::unordered_map<int, Texture> textures;
  std::unordered_map<int, isomer::d3d11::FloatBuffer> buffers;
};

#define TRY_D3D(call) do { HRESULT hr = (call); if (FAILED(hr)) return hr; } while (0)

static HRESULT Initialize(IsoD3D* d, HWND window, bool warp) {
  const D3D_FEATURE_LEVEL level = D3D_FEATURE_LEVEL_11_0;
  TRY_D3D(D3D11CreateDevice(nullptr, warp ? D3D_DRIVER_TYPE_WARP : D3D_DRIVER_TYPE_HARDWARE,
      nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT, &level, 1, D3D11_SDK_VERSION,
      &d->device, nullptr, &d->context));
  if (window) {
    ComPtr<IDXGIDevice> dxgi;
    ComPtr<IDXGIAdapter> adapter;
    ComPtr<IDXGIFactory> factory;
    TRY_D3D(d->device.As(&dxgi));
    TRY_D3D(dxgi->GetAdapter(&adapter));
    TRY_D3D(adapter->GetParent(IID_PPV_ARGS(&factory)));
    DXGI_SWAP_CHAIN_DESC desc = {};
    desc.BufferDesc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    desc.BufferCount = 2;
    desc.SampleDesc.Count = 1;
    desc.OutputWindow = window;
    desc.Windowed = TRUE;
    desc.SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD;
    TRY_D3D(factory->CreateSwapChain(d->device.Get(), &desc, &d->chain));
  }
  D3D11_RASTERIZER_DESC raster = {};
  raster.FillMode = D3D11_FILL_SOLID;
  raster.CullMode = D3D11_CULL_NONE;
  raster.DepthClipEnable = raster.ScissorEnable = TRUE;
  TRY_D3D(d->device->CreateRasterizerState(&raster, &d->raster));
  D3D11_SAMPLER_DESC sampler = {};
  sampler.Filter = D3D11_FILTER_MIN_MAG_MIP_LINEAR;
  sampler.AddressU = sampler.AddressV = sampler.AddressW = D3D11_TEXTURE_ADDRESS_CLAMP;
  sampler.ComparisonFunc = D3D11_COMPARISON_NEVER;
  sampler.MaxAnisotropy = 1;
  return d->device->CreateSamplerState(&sampler, &d->linear);
}

IsoD3D* iso_d3d_create(void* hwnd, int32_t forceWarp) {
  for (int warp = forceWarp ? 1 : 0; warp <= 1; ++warp) {
    std::unique_ptr<IsoD3D> d(new IsoD3D());
    if (SUCCEEDED(Initialize(d.get(), static_cast<HWND>(hwnd), warp != 0))) return d.release();
  }
  return nullptr;
}

void iso_d3d_release(IsoD3D* d) { delete d; }

void iso_d3d_destroy(IsoD3D* d, int id) {
  d->shaders.erase(id);
  d->pipelines.erase(id);
  d->textures.erase(id);
  d->buffers.erase(id);
}

int32_t iso_d3d_shader(IsoD3D* d, int id, int stage, const char* source, int length) {
  if (length <= 0 || unsigned(stage) > 1) return E_INVALIDARG;
  Shader shader;
  TRY_D3D(shader.Compile(d->device.Get(), stage ? Shader::Stage::Fragment : Shader::Stage::Vertex,
                         source, length, "Isomer Metal"));
  d->shaders[id] = shader;
  return S_OK;
}

// 0 disables blending, 1 is premultiplied, 4 is straight source alpha.
int32_t iso_d3d_pipeline(IsoD3D* d, int id, int vs, int ps, int blend) {
  auto v = d->shaders.find(vs), f = d->shaders.find(ps);
  if (v == d->shaders.end() || f == d->shaders.end() ||
      (blend != 0 && blend != 1 && blend != 4)) return E_INVALIDARG;
  Pipeline p;
  p.vertex = v->second;
  p.fragment = f->second;
  D3D11_BLEND_DESC desc = {};
  auto& rt = desc.RenderTarget[0];
  rt.BlendEnable = blend != 0;
  rt.SrcBlend = blend == 4 ? D3D11_BLEND_SRC_ALPHA : D3D11_BLEND_ONE;
  rt.SrcBlendAlpha = D3D11_BLEND_ONE;
  rt.DestBlend = rt.DestBlendAlpha = D3D11_BLEND_INV_SRC_ALPHA;
  rt.BlendOp = rt.BlendOpAlpha = D3D11_BLEND_OP_ADD;
  rt.RenderTargetWriteMask = D3D11_COLOR_WRITE_ENABLE_ALL;
  TRY_D3D(d->device->CreateBlendState(&desc, &p.blend));
  d->pipelines[id] = p;
  return S_OK;
}

int32_t iso_d3d_use(IsoD3D* d, int id) {
  auto it = d->pipelines.find(id);
  if (it == d->pipelines.end()) return E_INVALIDARG;
  it->second.vertex.Bind(d->context.Get());
  it->second.fragment.Bind(d->context.Get());
  d->context->OMSetBlendState(it->second.blend.Get(), nullptr, ~0u);
  return S_OK;
}

int32_t iso_d3d_buffer(IsoD3D* d, int id, const void* bytes, int length) {
  if (length <= 0) return E_INVALIDARG;
  isomer::d3d11::FloatBuffer buffer;
  TRY_D3D(buffer.Upload(d->device.Get(), bytes, length));
  d->buffers[id] = buffer;
  return S_OK;
}

int32_t iso_d3d_storage(IsoD3D* d, int stage, int slot, int id, int offset) {
  auto it = d->buffers.find(id);
  if (it == d->buffers.end() || unsigned(stage) > 1 || unsigned(slot) >= 31) return E_INVALIDARG;
  ComPtr<ID3D11ShaderResourceView> view;
  TRY_D3D(it->second.View(offset, &view));
  if (stage) d->context->PSSetShaderResources(slot, 1, view.GetAddressOf());
  else d->context->VSSetShaderResources(slot, 1, view.GetAddressOf());
  return S_OK;
}

int32_t iso_d3d_constant(IsoD3D* d, int stage, int slot, const void* bytes, int length) {
  // Renderer uniforms are one float4x4. Discard renames storage while
  // earlier draws still use it. Never overwrite another stage or slot.
  if (unsigned(stage) > 1 || unsigned(slot) >= 14 || !bytes || length != 64) return E_INVALIDARG;
  auto& buffer = d->constants[stage][slot];
  if (!buffer) {
    D3D11_BUFFER_DESC desc = {};
    desc.ByteWidth = 64;
    desc.Usage = D3D11_USAGE_DYNAMIC;
    desc.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
    desc.CPUAccessFlags = D3D11_CPU_ACCESS_WRITE;
    TRY_D3D(d->device->CreateBuffer(&desc, nullptr, &buffer));
  }
  D3D11_MAPPED_SUBRESOURCE mapped = {};
  TRY_D3D(d->context->Map(buffer.Get(), 0, D3D11_MAP_WRITE_DISCARD, 0, &mapped));
  std::memcpy(mapped.pData, bytes, 64);
  d->context->Unmap(buffer.Get(), 0);
  if (stage) d->context->PSSetConstantBuffers(slot, 1, buffer.GetAddressOf());
  else d->context->VSSetConstantBuffers(slot, 1, buffer.GetAddressOf());
  return S_OK;
}

int32_t iso_d3d_texture(IsoD3D* d, int id, int width, int height, int format) {
  if (width <= 0 || height <= 0 || (format != 70 && format != 80)) return E_INVALIDARG;
  Texture t;
  t.width = width;
  t.height = height;
  D3D11_TEXTURE2D_DESC desc = {};
  desc.Width = width;
  desc.Height = height;
  desc.Format = format == 80 ? DXGI_FORMAT_B8G8R8A8_UNORM : DXGI_FORMAT_R8G8B8A8_UNORM;
  desc.MipLevels = desc.ArraySize = desc.SampleDesc.Count = 1;
  desc.BindFlags = D3D11_BIND_SHADER_RESOURCE;
  if (format == 80) desc.BindFlags |= D3D11_BIND_RENDER_TARGET;
  TRY_D3D(d->device->CreateTexture2D(&desc, nullptr, &t.image));
  TRY_D3D(d->device->CreateShaderResourceView(t.image.Get(), nullptr, &t.view));
  if (format == 80) {
    TRY_D3D(d->device->CreateRenderTargetView(t.image.Get(), nullptr, &t.target));
  }
  d->textures[id] = t;
  return S_OK;
}

int32_t iso_d3d_write(IsoD3D* d, int id, int x, int y, int width, int height,
                      int pitch, const void* bytes, int length) {
  auto it = d->textures.find(id);
  if (it == d->textures.end() || !bytes || x < 0 || y < 0 || width <= 0 || height <= 0 ||
      width > it->second.width - x || height > it->second.height - y ||
      pitch < 4 * width || int64_t(pitch) * (height - 1) + 4 * width > length) return E_INVALIDARG;
  D3D11_BOX box = {UINT(x), UINT(y), 0, UINT(x + width), UINT(y + height), 1};
  d->context->UpdateSubresource(it->second.image.Get(), 0, &box, bytes, pitch, 0);
  return S_OK;
}

int32_t iso_d3d_sample(IsoD3D* d, int stage, int slot, int id) {
  auto it = d->textures.find(id);
  if (it == d->textures.end() || unsigned(stage) > 1 || slot < 32 || slot >= 128) return E_INVALIDARG;
  auto view = it->second.view.GetAddressOf();
  if (stage) d->context->PSSetShaderResources(slot, 1, view);
  else d->context->VSSetShaderResources(slot, 1, view);
  return S_OK;
}

int32_t iso_d3d_sampler(IsoD3D* d, int stage, int slot) {
  if (unsigned(stage) > 1 || unsigned(slot) >= 16) return E_INVALIDARG;
  if (stage) d->context->PSSetSamplers(slot, 1, d->linear.GetAddressOf());
  else d->context->VSSetSamplers(slot, 1, d->linear.GetAddressOf());
  return S_OK;
}

int32_t iso_d3d_begin(IsoD3D* d, int id, int width, int height, int clear,
                      float r, float g, float b, float a) {
  auto it = d->textures.find(id);
  if (it == d->textures.end() || !it->second.target || width != it->second.width ||
      height != it->second.height) return E_INVALIDARG;
  auto& target = it->second.target;
  d->context->OMSetRenderTargets(1, target.GetAddressOf(), nullptr);
  if (clear) {
    const float color[] = {r, g, b, a};
    d->context->ClearRenderTargetView(target.Get(), color);
  }
  d->context->RSSetState(d->raster.Get());
  d->context->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
  iso_d3d_viewport(d, 0, 0, float(width), float(height), 0, 1);
  iso_d3d_scissor(d, 0, 0, width, height);
  return S_OK;
}

void iso_d3d_viewport(IsoD3D* d, float x, float y, float w, float h, float nearZ, float farZ) {
  const D3D11_VIEWPORT v = {x, y, w, h, nearZ, farZ};
  d->context->RSSetViewports(1, &v);
}

void iso_d3d_scissor(IsoD3D* d, int x, int y, int right, int bottom) {
  const D3D11_RECT rect = {x, y, right, bottom};
  d->context->RSSetScissorRects(1, &rect);
}

void iso_d3d_draw(IsoD3D* d, int start, int count, int instances, int base) {
  d->context->DrawInstanced(count, instances, start, base);
}

void iso_d3d_end(IsoD3D* d) {
  // Release references to the previous pass, including all sampled textures.
  d->context->ClearState();
}

int32_t iso_d3d_read(IsoD3D* d, int id, void* bytes, int length) {
  auto it = d->textures.find(id);
  if (it == d->textures.end() || !bytes ||
      int64_t(it->second.width) * it->second.height * 4 > length) return E_INVALIDARG;
  D3D11_TEXTURE2D_DESC desc;
  it->second.image->GetDesc(&desc);
  desc.Usage = D3D11_USAGE_STAGING;
  desc.BindFlags = 0;
  desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
  ComPtr<ID3D11Texture2D> staging;
  TRY_D3D(d->device->CreateTexture2D(&desc, nullptr, &staging));
  d->context->CopyResource(staging.Get(), it->second.image.Get());
  D3D11_MAPPED_SUBRESOURCE mapped = {};
  TRY_D3D(d->context->Map(staging.Get(), 0, D3D11_MAP_READ, 0, &mapped));
  for (UINT y = 0; y < desc.Height; ++y) {
    std::memcpy(static_cast<BYTE*>(bytes) + y * desc.Width * 4,
                static_cast<const BYTE*>(mapped.pData) + y * mapped.RowPitch, desc.Width * 4);
  }
  d->context->Unmap(staging.Get(), 0);
  return S_OK;
}

int32_t iso_d3d_present(IsoD3D* d, int id) {
  auto it = d->textures.find(id);
  if (!d->chain || it == d->textures.end() || !it->second.target) return E_INVALIDARG;
  DXGI_SWAP_CHAIN_DESC desc;
  TRY_D3D(d->chain->GetDesc(&desc));
  const auto& t = it->second;
  if (desc.BufferDesc.Width != UINT(t.width) || desc.BufferDesc.Height != UINT(t.height)) {
    TRY_D3D(d->chain->ResizeBuffers(0, t.width, t.height, DXGI_FORMAT_UNKNOWN, 0));
  }
  ComPtr<ID3D11Texture2D> back;
  TRY_D3D(d->chain->GetBuffer(0, IID_PPV_ARGS(&back)));
  d->context->CopyResource(back.Get(), t.image.Get());
  return d->chain->Present(1, 0);
}

// MetalBackend completion means the submitted work has finished. A staging
// read already synchronizes its own copy, but a draw-only stream has none.
extern "C" int32_t iso_d3d_finish(IsoD3D* d) {
  const D3D11_QUERY_DESC desc = {D3D11_QUERY_EVENT, 0};
  ComPtr<ID3D11Query> event;
  TRY_D3D(d->device->CreateQuery(&desc, &event));
  d->context->End(event.Get());
  d->context->Flush();
  HRESULT status;
  while ((status = d->context->GetData(event.Get(), nullptr, 0, D3D11_ASYNC_GETDATA_DONOTFLUSH)) == S_FALSE)
    SwitchToThread();
  return status;
}
