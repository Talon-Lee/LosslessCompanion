// output_wasapi.cpp unchanged, with device enumeration redirected to the simulated DAC.
#define WIN32_LEAN_AND_MEAN
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <objbase.h>
extern "C" HRESULT SimCoCreateInstance(REFCLSID, IUnknown*, DWORD, REFIID, void**);
#define CoCreateInstance SimCoCreateInstance
#include "../src/output_wasapi.cpp"
