#include "metal/d3d11/native/Shaders.h"

#include <d3dcompiler.h>
#include <cstdio>

namespace isomer {
namespace d3d11 {

HRESULT Shader::Compile(ID3D11Device* device, Stage stage, const char* source,
                        SIZE_T length, const char* label) {
  if (!device || !source || !length) return E_INVALIDARG;
  const char* profile = stage == Stage::Vertex ? "vs_5_0" : "ps_5_0";
  Microsoft::WRL::ComPtr<ID3DBlob> code, diagnostics;
  HRESULT result = D3DCompile(source, length, label, nullptr, nullptr, "main", profile,
                              0, 0, &code, &diagnostics);
  if (diagnostics) {
    std::fprintf(stderr, "D3DCompile %s (%s): %s\n", label ? label : "Metal shader", profile,
                 static_cast<const char*>(diagnostics->GetBufferPointer()));
  }
  if (FAILED(result)) return result;
  return Load(device, stage, code->GetBufferPointer(), code->GetBufferSize());
}

HRESULT Shader::Load(ID3D11Device* device, Stage stage, const void* bytecode, SIZE_T length) {
  if (!device || !bytecode || !length) return E_INVALIDARG;
  if (vertex_ || fragment_) return E_UNEXPECTED;
  if (stage == Stage::Vertex) {
    return device->CreateVertexShader(bytecode, length, nullptr, &vertex_);
  }
  return device->CreatePixelShader(bytecode, length, nullptr, &fragment_);
}

void Shader::Bind(ID3D11DeviceContext* context) const {
  if (vertex_) context->VSSetShader(vertex_.Get(), nullptr, 0);
  if (fragment_) context->PSSetShader(fragment_.Get(), nullptr, 0);
}

}  // namespace d3d11
}  // namespace isomer
