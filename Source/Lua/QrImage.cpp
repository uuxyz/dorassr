#include "Lua/QrImage.h"
#include "3rdParty/quirc/quirc.h"
#include <cstring>
#include <memory>
#define STBI_MAX_DIMENSIONS 2048
#define STBI_ONLY_JPEG
#define STBI_NO_STDIO
#define STB_IMAGE_STATIC
#define STB_IMAGE_IMPLEMENTATION
#include "3rdParty/bimg/3rdparty/stb/stb_image.h"

namespace Dora {
CameraPixels decodeCameraJpeg(const std::string& bytes, int rotation) {
	if (bytes.empty() || bytes.size() > (2u << 20)) return {};
	auto src = reinterpret_cast<const unsigned char*>(bytes.data());
	int n = static_cast<int>(bytes.size()), w, h, channels;
	if (!stbi_info_from_memory(src, n, &w, &h, &channels)
		|| w <= 0 || h <= 0 || w > 2048 || h > 2048 || w*h > 2097152) return {};
	std::unique_ptr<unsigned char, decltype(&stbi_image_free)> pixels(
		stbi_load_from_memory(src, n, &w, &h, &channels, 4), stbi_image_free);
	if (!pixels) return {};
	bool swap = rotation == 90 || rotation == 270;
	CameraPixels result{swap ? h : w, swap ? w : h, {}};
	result.rgba.resize(static_cast<size_t>(w)*h*4);
	for (int y = 0; y < h; ++y) {
		for (int x = 0; x < w; ++x) {
			int dx = x, dy = y;
			switch (rotation) {
				case 90: dx = h-1-y; dy = x; break;
				case 180: dx = w-1-x; dy = h-1-y; break;
				case 270: dx = y; dy = w-1-x; break;
			}
			std::memcpy(result.rgba.data() + (dy*result.width+dx)*4, pixels.get() + (y*w+x)*4, 4);
		}
	}
	return result;
}

std::string decodeQrJpeg(const std::string& bytes) {
	if (bytes.empty() || bytes.size() > (2u << 20)) return {};
	auto src = reinterpret_cast<const unsigned char*>(bytes.data());
	int n = static_cast<int>(bytes.size()), w, h, channels;
	if (!stbi_info_from_memory(src, n, &w, &h, &channels)
		|| w <= 0 || h <= 0 || w > 2048 || h > 2048 || w*h > 2097152) return {};
	std::unique_ptr<unsigned char, decltype(&stbi_image_free)> pixels(
		stbi_load_from_memory(src,n,&w,&h,&channels,1), stbi_image_free);
	if (!pixels) return {};
	std::unique_ptr<quirc, decltype(&quirc_destroy)> qr(quirc_new(), quirc_destroy);
	if (!qr || quirc_resize(qr.get(), w, h) < 0) return {};
	std::memcpy(quirc_begin(qr.get(), nullptr, nullptr), pixels.get(), static_cast<size_t>(w)*h);
	quirc_end(qr.get());
	for (int i=0;i<quirc_count(qr.get());++i) {
		quirc_code code; quirc_data data;
		quirc_extract(qr.get(), i, &code);
		auto result = quirc_decode(&code, &data);
		if (result == QUIRC_ERROR_DATA_ECC) {
			quirc_flip(&code);
			result = quirc_decode(&code, &data);
		}
		if (result == QUIRC_SUCCESS) return {reinterpret_cast<const char*>(data.payload),static_cast<size_t>(data.payload_len)};
	}
	return {};
}
}
