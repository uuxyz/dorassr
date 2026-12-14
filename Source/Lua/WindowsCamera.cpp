#include "Lua/DesktopCamera.h"
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <wrl/client.h>
#include <thread>

namespace Dora {
using Microsoft::WRL::ComPtr;
struct WindowsCapture final : DesktopCamera {
	ComPtr<IMFMediaSource> source;
	void close() override {
		ComPtr<IMFMediaSource> current;
		{
			std::lock_guard lock(mutex);
			status = "closed";
			latest = {};
			current = source;
		}
		// Interrupt a pending ReadSample on an MTA thread without blocking Lua.
		if (current) std::thread([current] {
			auto hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
			if (SUCCEEDED(hr)) { current->Shutdown(); CoUninitialize(); }
		}).detach();
	}

	HRESULT run() {
		ComPtr<IMFAttributes> filter;
		HRESULT hr = MFCreateAttributes(&filter, 1);
		if (FAILED(hr)) return hr;
		hr = filter->SetGUID(MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE, MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE_VIDCAP_GUID);
		if (FAILED(hr)) return hr;
		IMFActivate** devices = nullptr;
		UINT32 count = 0;
		hr = MFEnumDeviceSources(filter.Get(), &devices, &count);
		if (FAILED(hr)) return hr;
		ComPtr<IMFMediaSource> camera;
		hr = count ? devices[0]->ActivateObject(IID_PPV_ARGS(camera.GetAddressOf())) : MF_E_NOT_FOUND;
		for (UINT32 i = 0; i < count; ++i) devices[i]->Release();
		CoTaskMemFree(devices);
		if (FAILED(hr)) return hr;
		{
			std::lock_guard lock(mutex);
			if (status == "closed") { camera->Shutdown(); return S_OK; }
			source = camera;
		}
		ComPtr<IMFSourceReader> reader;
		hr = MFCreateSourceReaderFromMediaSource(camera.Get(), nullptr, &reader);
		if (FAILED(hr)) return hr;
		const DWORD stream = MF_SOURCE_READER_FIRST_VIDEO_STREAM;
		ComPtr<IMFMediaType> selected;
		UINT32 width = 0, height = 0;
		for (DWORD i = 0;; ++i) {
			ComPtr<IMFMediaType> type;
			if (FAILED(reader->GetNativeMediaType(stream, i, &type))) break;
			GUID format{}; UINT32 w = 0, h = 0;
			if (SUCCEEDED(type->GetGUID(MF_MT_SUBTYPE, &format)) && format == MFVideoFormat_MJPG
				&& SUCCEEDED(MFGetAttributeSize(type.Get(), MF_MT_FRAME_SIZE, &w, &h)) &&
				w && h && w <= 4096 && h <= 4096 && (!selected || w*h < width*height)) {
				selected = type; width = w; height = h;
			}
		}
		if (!selected) return MF_E_INVALIDMEDIATYPE;
		hr = reader->SetCurrentMediaType(stream, nullptr, selected.Get());
		if (FAILED(hr)) return hr;
		for (;;) {
			{
				std::lock_guard lock(mutex);
				if (status == "closed") break;
				status = "running";
			}
			ComPtr<IMFSample> sample;
			DWORD flags = 0; LONGLONG time = 0;
			hr = reader->ReadSample(stream, 0, nullptr, &flags, &time, &sample);
			if (FAILED(hr) || (flags & (MF_SOURCE_READERF_ENDOFSTREAM | MF_SOURCE_READERF_ERROR))) break;
			if (!sample) continue;
			ComPtr<IMFMediaBuffer> buffer;
			if (FAILED(sample->ConvertToContiguousBuffer(&buffer))) continue;
			BYTE* bytes; DWORD size;
			if (FAILED(buffer->Lock(&bytes, nullptr, &size))) continue;
			if (size && size <= (8u << 20)) {
				std::lock_guard lock(mutex);
				if (status == "running") {
					latest.jpeg.assign(reinterpret_cast<const char*>(bytes), size);
					latest.width = width; latest.height = height; latest.timestampUs = time / 10;
				}
			}
			buffer->Unlock();
		}
		return hr;
	}
};

std::shared_ptr<DesktopCamera> openDesktopCamera(const std::string&) {
	auto state = std::make_shared<WindowsCapture>();
	std::thread([state] {
		auto init = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
		auto startup = SUCCEEDED(init) ? MFStartup(MF_VERSION) : init;
		auto hr = SUCCEEDED(startup) ? state->run() : startup;
		ComPtr<IMFMediaSource> source;
		{
			std::lock_guard lock(state->mutex);
			source.Swap(state->source);
			if (state->status != "closed") state->status = hr == E_ACCESSDENIED ? "permission denied" :
				hr == MF_E_INVALIDMEDIATYPE ? "MJPEG unavailable" : "camera unavailable or disconnected";
		}
		if (source) { source->Shutdown(); source.Reset(); }
		if (SUCCEEDED(startup)) MFShutdown();
		if (SUCCEEDED(init)) CoUninitialize();
	}).detach();
	return state;
}
}
