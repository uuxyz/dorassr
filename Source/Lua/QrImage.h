#pragma once
#include <string>
namespace Dora {
struct CameraPixels {
	int width = 0, height = 0;
	std::string rgba;
};
CameraPixels decodeCameraJpeg(const std::string& bytes, int rotation);
std::string decodeQrJpeg(const std::string& bytes);
}
