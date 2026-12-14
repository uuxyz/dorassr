#pragma once
#include <cstdint>
#include <memory>
#include <mutex>
#include <string>

namespace Dora {
struct CameraFrame {
	std::string jpeg;
	int width = 0, height = 0;
	int64_t timestampUs = 0;
};

struct DesktopCamera {
	virtual ~DesktopCamera() = default;
	virtual void close() = 0;
	std::mutex mutex;
	CameraFrame latest;
	std::string status = "opening";
};

// The platform retains the session while permission or acquisition is pending.
std::shared_ptr<DesktopCamera> openDesktopCamera(const std::string& selector);
}
