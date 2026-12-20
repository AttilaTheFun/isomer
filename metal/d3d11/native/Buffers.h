#pragma once

#include <d3d11.h>
#include <wrl/client.h>

namespace isomer {
namespace d3d11 {

// One upload can serve several setBytes arguments. Offsets are in bytes.
class FloatBuffer {
 public:
  HRESULT Upload(ID3D11Device* device, const void* data, SIZE_T length);
  HRESULT View(UINT offset, ID3D11ShaderResourceView** result) const;

 private:
  Microsoft::WRL::ComPtr<ID3D11Buffer> buffer_;
  UINT length_ = 0;
};

// D3D11.0 binds a whole constant buffer. Copy the requested range rather
// than depending on SetConstantBuffers1 and optional D3D11.1 support.
HRESULT ConstantSlice(ID3D11Device* device, const void* data, SIZE_T length,
                      UINT offset, UINT count, ID3D11Buffer** result);

}  // namespace d3d11
}  // namespace isomer
