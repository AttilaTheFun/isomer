#pragma once

#include <d3d11.h>
#include <wrl/client.h>

namespace isomer {
namespace d3d11 {

// One object per Metal createShader command. A pipeline keeps its shader
// objects alive and binds them without compiling again at draw time.
class Shader {
 public:
  enum class Stage { Vertex, Fragment };

  HRESULT Compile(ID3D11Device* device, Stage stage, const char* source,
                  SIZE_T length, const char* label);
  HRESULT Load(ID3D11Device* device, Stage stage, const void* bytecode, SIZE_T length);
  void Bind(ID3D11DeviceContext* context) const;

 private:
  Microsoft::WRL::ComPtr<ID3D11VertexShader> vertex_;
  Microsoft::WRL::ComPtr<ID3D11PixelShader> fragment_;
};

}  // namespace d3d11
}  // namespace isomer
