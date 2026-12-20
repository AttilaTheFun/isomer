#include "metal/d3d11/native/Buffers.h"
#include <climits>

namespace isomer {
namespace d3d11 {

HRESULT FloatBuffer::Upload(ID3D11Device* device, const void* data, SIZE_T length) {
  if (!device || !data || !length || length > UINT_MAX || length % sizeof(float) || buffer_)
    return E_INVALIDARG;
  D3D11_BUFFER_DESC desc = {};
  desc.ByteWidth = static_cast<UINT>(length);
  desc.Usage = D3D11_USAGE_IMMUTABLE;
  desc.BindFlags = D3D11_BIND_SHADER_RESOURCE;
  desc.MiscFlags = D3D11_RESOURCE_MISC_BUFFER_STRUCTURED;
  desc.StructureByteStride = sizeof(float);
  D3D11_SUBRESOURCE_DATA initial = {data};
  HRESULT hr = device->CreateBuffer(&desc, &initial, &buffer_);
  if (SUCCEEDED(hr)) length_ = desc.ByteWidth;
  return hr;
}

HRESULT FloatBuffer::View(UINT offset, ID3D11ShaderResourceView** result) const {
  if (!result || !buffer_ || offset >= length_ || offset % sizeof(float)) return E_INVALIDARG;
  D3D11_SHADER_RESOURCE_VIEW_DESC view = {};
  view.ViewDimension = D3D11_SRV_DIMENSION_BUFFER;
  view.Buffer.FirstElement = offset / sizeof(float);
  view.Buffer.NumElements = (length_ - offset) / sizeof(float);
  Microsoft::WRL::ComPtr<ID3D11Device> device;
  buffer_->GetDevice(&device);
  return device->CreateShaderResourceView(buffer_.Get(), &view, result);
}

HRESULT ConstantSlice(ID3D11Device* device, const void* data, SIZE_T length,
                      UINT offset, UINT count, ID3D11Buffer** result) {
  if (!device || !data || !result || offset % 256 || !count || count % 16 ||
      count > 16 * D3D11_REQ_CONSTANT_BUFFER_ELEMENT_COUNT ||
      offset > length || count > length - offset) return E_INVALIDARG;
  D3D11_BUFFER_DESC desc = {};
  desc.ByteWidth = count;
  desc.Usage = D3D11_USAGE_IMMUTABLE;
  desc.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
  D3D11_SUBRESOURCE_DATA initial = {static_cast<const BYTE*>(data) + offset};
  return device->CreateBuffer(&desc, &initial, result);
}

}  // namespace d3d11
}  // namespace isomer
