#include "Const/Header.h"
#include "SDL.h"
#if BX_PLATFORM_OSX || BX_PLATFORM_IOS || BX_PLATFORM_WINDOWS
#include "Lua/DesktopCamera.h"
#endif
extern "C" {
#include "lua.h"
#include "lauxlib.h"
}
#if BX_PLATFORM_ANDROID
#include <jni.h>
#elif BX_PLATFORM_LINUX
#include <cerrno>
#include <fcntl.h>
#include <linux/videodev2.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>
#endif

NS_DORA_BEGIN
namespace {
constexpr char sessionType[] = "Dora.CameraInput";
struct Camera {
#if BX_PLATFORM_OSX || BX_PLATFORM_IOS || BX_PLATFORM_WINDOWS
	std::shared_ptr<DesktopCamera> desktop;
#elif BX_PLATFORM_ANDROID
	jobject object = nullptr;
#elif BX_PLATFORM_LINUX
	struct Mapping { void* data = MAP_FAILED; size_t size = 0; };
	int fd = -1;
	std::array<Mapping, 4> buffers{};
	unsigned width = 0, height = 0;
#endif
	bool closed = false;
};

Camera& camera(lua_State* L) {
	return *static_cast<Camera*>(luaL_checkudata(L, 1, sessionType));
}

int failure(lua_State* L, const char* message) {
	lua_pushnil(L);
	lua_pushstring(L, message);
	return 2;
}

int closeCamera(lua_State* L) {
	auto& cam = camera(L);
	if (cam.closed) return 0;
	cam.closed = true;
#if BX_PLATFORM_OSX || BX_PLATFORM_IOS || BX_PLATFORM_WINDOWS
	if (cam.desktop) cam.desktop->close();
	cam.desktop.reset();
#elif BX_PLATFORM_ANDROID
	if (cam.object) {
		auto env = static_cast<JNIEnv*>(SDL_GetAndroidJNIEnv());
		auto cls = env->GetObjectClass(cam.object);
		auto method = env->GetMethodID(cls, "close", "()V");
		if (method) env->CallVoidMethod(cam.object, method);
		if (env->ExceptionCheck()) env->ExceptionClear();
		env->DeleteLocalRef(cls);
		env->DeleteGlobalRef(cam.object);
		cam.object = nullptr;
	}
#elif BX_PLATFORM_LINUX
	if (cam.fd >= 0) {
		int type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
		ioctl(cam.fd, VIDIOC_STREAMOFF, &type);
		for (auto& buf : cam.buffers) if (buf.data != MAP_FAILED) munmap(buf.data, buf.size);
		::close(cam.fd);
		cam.fd = -1;
	}
#endif
	return 0;
}

#if BX_PLATFORM_LINUX && !BX_PLATFORM_ANDROID
int control(int fd, unsigned long request, void* data) {
	int result;
	do { result = ioctl(fd, request, data); } while (result < 0 && errno == EINTR);
	return result;
}

const char* startVideo(Camera& cam, const char* name) {
	cam.fd = open(name, O_RDWR | O_NONBLOCK | O_CLOEXEC);
	if (cam.fd < 0) return strerror(errno);
	v4l2_capability caps{};
	if (control(cam.fd, VIDIOC_QUERYCAP, &caps) < 0) return strerror(errno);
	auto flags = caps.capabilities & V4L2_CAP_DEVICE_CAPS ? caps.device_caps : caps.capabilities;
	if (!(flags & V4L2_CAP_VIDEO_CAPTURE) || !(flags & V4L2_CAP_STREAMING)) return "unavailable";
	v4l2_format fmt{};
	fmt.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
	fmt.fmt.pix.width = 320; fmt.fmt.pix.height = 240;
	fmt.fmt.pix.pixelformat = V4L2_PIX_FMT_MJPEG;
	fmt.fmt.pix.field = V4L2_FIELD_ANY;
	if (control(cam.fd, VIDIOC_S_FMT, &fmt) < 0) return strerror(errno);
	if (fmt.fmt.pix.pixelformat != V4L2_PIX_FMT_MJPEG) return "MJPEG unavailable";
	cam.width = fmt.fmt.pix.width; cam.height = fmt.fmt.pix.height;
	v4l2_requestbuffers req{};
	req.count = cam.buffers.size();
	req.type = fmt.type; req.memory = V4L2_MEMORY_MMAP;
	if (control(cam.fd, VIDIOC_REQBUFS, &req) < 0) return strerror(errno);
	if (!req.count || req.count > cam.buffers.size()) return "invalid camera buffer count";
	for (unsigned i = 0; i < req.count; ++i) {
		v4l2_buffer b{};
		b.type = req.type; b.memory = req.memory; b.index = i;
		if (control(cam.fd, VIDIOC_QUERYBUF, &b) < 0) return strerror(errno);
		auto& mapped = cam.buffers[i];
		mapped.size = b.length;
		mapped.data = mmap(nullptr, b.length, PROT_READ | PROT_WRITE, MAP_SHARED, cam.fd, b.m.offset);
		if (mapped.data == MAP_FAILED || control(cam.fd, VIDIOC_QBUF, &b) < 0) return strerror(errno);
	}
	if (control(cam.fd, VIDIOC_STREAMON, &req.type) < 0) return strerror(errno);
	return nullptr;
}
#endif

int openCamera(lua_State* L) {
#if BX_PLATFORM_ANDROID || BX_PLATFORM_LINUX
#if BX_PLATFORM_ANDROID
	const char* const options[] = {"back", "front", nullptr};
	bool front = luaL_checkoption(L, 1, "back", options) == 1;
#else
	const char* name = luaL_optstring(L, 1, "/dev/video0");
	std::string_view path(name);
	luaL_argcheck(L, path.starts_with("/dev/video") && path.size() > 10
		&& path.find_first_not_of("0123456789", 10) == path.npos, 1, "expected /dev/videoN");
#endif
	auto cam = new (lua_newuserdatauv(L, sizeof(Camera), 0)) Camera();
	luaL_setmetatable(L, sessionType);
#if BX_PLATFORM_ANDROID
	auto env = static_cast<JNIEnv*>(SDL_GetAndroidJNIEnv());
	if (env->PushLocalFrame(8) < 0) return failure(L, "JNI frame unavailable");
	auto activity = static_cast<jobject>(SDL_GetAndroidActivity());
	if (activity) {
		auto method = env->GetMethodID(env->GetObjectClass(activity), "newCameraInput", "(Z)Lorg/ippclub/dorassr/CameraInput;");
		if (method) {
			auto local = env->CallObjectMethod(activity, method, front ? JNI_TRUE : JNI_FALSE);
			if (!env->ExceptionCheck() && local) cam->object = env->NewGlobalRef(local);
		}
	}
	if (env->ExceptionCheck()) env->ExceptionClear();
	env->PopLocalFrame(nullptr);
	if (!cam->object) return failure(L, "camera initialization failed");
#else
	if (auto error = startVideo(*cam, name)) {
		std::string detail(error);
		if (lua_gettop(L) > 1) lua_replace(L, 1);
		closeCamera(L);
		return failure(L, detail.c_str());
	}
#endif
	return 1;
#elif BX_PLATFORM_OSX || BX_PLATFORM_IOS || BX_PLATFORM_WINDOWS
	const char* selector = luaL_optstring(L, 1, "default");
	auto cam = new (lua_newuserdatauv(L, sizeof(Camera), 0)) Camera();
	luaL_setmetatable(L, sessionType);
	cam->desktop = openDesktopCamera(selector);
	return 1;
#else
	return failure(L, "unavailable");
#endif
}

int readCamera(lua_State* L) {
	auto& cam = camera(L);
	if (cam.closed) return failure(L, "closed");
#if BX_PLATFORM_OSX || BX_PLATFORM_IOS || BX_PLATFORM_WINDOWS
	CameraFrame frame;
	std::string status;
	{
		std::lock_guard lock(cam.desktop->mutex);
		std::swap(frame, cam.desktop->latest);
		status = cam.desktop->status;
	}
	if (frame.jpeg.empty()) return failure(L, status.c_str());
	lua_pushlstring(L, frame.jpeg.data(), frame.jpeg.size());
	lua_pushinteger(L, frame.width); lua_pushinteger(L, frame.height); lua_pushinteger(L, 0);
	lua_pushinteger(L, frame.timestampUs);
	return 5;
#elif BX_PLATFORM_ANDROID
	auto env = static_cast<JNIEnv*>(SDL_GetAndroidJNIEnv());
	if (env->PushLocalFrame(12) < 0) return failure(L, "JNI frame unavailable");
	auto cls = env->GetObjectClass(cam.object);
	auto method = env->GetMethodID(cls, "read", "([J)[B");
	auto stateField = env->GetFieldID(cls, "state", "Ljava/lang/String;");
	auto info = env->NewLongArray(4);
	auto bytes = method && stateField && info ? static_cast<jbyteArray>(env->CallObjectMethod(cam.object, method, info)) : nullptr;
	int count = 2;
	if (env->ExceptionCheck() || !method || !stateField || !info) {
		env->ExceptionClear();
		failure(L, "camera read failed");
	} else if (bytes) {
		jlong fields[4];
		env->GetLongArrayRegion(info, 0, 4, fields);
		auto size = env->GetArrayLength(bytes);
		auto data = env->GetByteArrayElements(bytes, nullptr);
		if (data) {
			lua_pushlstring(L, reinterpret_cast<const char*>(data), size);
			env->ReleaseByteArrayElements(bytes, data, JNI_ABORT);
			for (auto value : fields) lua_pushinteger(L, value);
			count = 5;
		} else { env->ExceptionClear(); failure(L, "frame unavailable"); }
	} else {
		auto status = static_cast<jstring>(env->GetObjectField(cam.object, stateField));
		auto text = env->GetStringUTFChars(status, nullptr);
		failure(L, text ? text : "camera read failed");
		if (text) env->ReleaseStringUTFChars(status, text);
	}
	env->PopLocalFrame(nullptr);
	return count;
#elif BX_PLATFORM_LINUX
	v4l2_buffer b{};
	b.type = V4L2_BUF_TYPE_VIDEO_CAPTURE; b.memory = V4L2_MEMORY_MMAP;
	if (control(cam.fd, VIDIOC_DQBUF, &b) < 0)
		return failure(L, errno == EAGAIN ? "running" : strerror(errno));
	bool valid = b.index < cam.buffers.size() && b.bytesused > 0
		&& b.bytesused <= cam.buffers[b.index].size && !(b.flags & V4L2_BUF_FLAG_ERROR);
	if (valid) lua_pushlstring(L, static_cast<const char*>(cam.buffers[b.index].data), b.bytesused);
	if (control(cam.fd, VIDIOC_QBUF, &b) < 0) return failure(L, strerror(errno));
	if (!valid) return failure(L, "invalid frame");
	lua_pushinteger(L, cam.width); lua_pushinteger(L, cam.height); lua_pushinteger(L, 0);
	lua_pushinteger(L, static_cast<lua_Integer>(b.timestamp.tv_sec)*1000000 + b.timestamp.tv_usec);
	return 5;
#else
	return failure(L, "unavailable");
#endif
}
}
static int freeCamera(lua_State* L) {
	closeCamera(L);
	std::destroy_at(&camera(L));
	return 0;
}

int luaopen_dora_camera_input(lua_State* L) {
	luaL_newmetatable(L, sessionType);
	lua_pushcfunction(L, freeCamera);
	lua_setfield(L, -2, "__gc");
	lua_pop(L, 1);
	const luaL_Reg functions[] = {{"open", openCamera}, {"read", readCamera}, {"close", closeCamera}, {nullptr, nullptr}};
	luaL_newlib(L, functions);
	return 1;
}
NS_DORA_END
