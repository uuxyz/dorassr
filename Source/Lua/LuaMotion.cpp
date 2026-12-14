#include "Const/Header.h"
#include "SDL.h"
extern "C" {
#include "lua.h"
#include "lauxlib.h"
}

NS_DORA_BEGIN
namespace {
constexpr char motionType[] = "Dora.MotionInput";
SDL_Sensor*& motion(lua_State* L) {
	return *static_cast<SDL_Sensor**>(luaL_checkudata(L, 1, motionType));
}

int openMotion(lua_State* L) {
	const char* const types[] = {"accelerometer", "gyroscope", nullptr};
	auto type = luaL_checkoption(L, 1, nullptr, types) == 0 ? SDL_SENSOR_ACCEL : SDL_SENSOR_GYRO;
	if (!SDL_WasInit(SDL_INIT_SENSOR) && !SDL_InitSubSystem(SDL_INIT_SENSOR)) {
		lua_pushnil(L);
		lua_pushstring(L, SDL_GetError());
		return 2;
	}
	int count = 0;
	auto ids = SDL_GetSensors(&count);
	DEFER(SDL_free(ids));
	for (int i = 0; i < count; ++i) {
		if (SDL_GetSensorTypeForID(ids[i]) != type) continue;
		auto handle = static_cast<SDL_Sensor**>(lua_newuserdatauv(L, sizeof(SDL_Sensor*), 0));
		*handle = SDL_OpenSensor(ids[i]);
		if (*handle) {
			luaL_setmetatable(L, motionType);
			return 1;
		}
		lua_pop(L, 1);
		lua_pushnil(L);
		lua_pushstring(L, SDL_GetError());
		return 2;
	}
	lua_pushnil(L);
	lua_pushliteral(L, "unavailable");
	return 2;
}

int readMotion(lua_State* L) {
	auto sensor = motion(L);
	luaL_argcheck(L, sensor != nullptr, 1, "sensor closed");
	float xyz[3];
	SDL_UpdateSensors();
	if (!SDL_GetSensorData(sensor, xyz, 3))
		return luaL_error(L, "%s", SDL_GetError());
	for (float value : xyz) lua_pushnumber(L, value);
	// SDL3 polling exposes no hardware timestamp. Zero means unavailable.
	lua_pushinteger(L, 0);
	return 4;
}

int closeMotion(lua_State* L) {
	auto& sensor = motion(L);
	if (sensor) SDL_CloseSensor(std::exchange(sensor, nullptr));
	return 0;
}
}

int luaopen_dora_motion(lua_State* L) {
	luaL_newmetatable(L, motionType);
	lua_pushcfunction(L, closeMotion);
	lua_setfield(L, -2, "__gc");
	lua_pop(L, 1);
	const luaL_Reg functions[] = {{"open", openMotion}, {"read", readMotion}, {"close", closeMotion}, {nullptr, nullptr}};
	luaL_newlib(L, functions);
	return 1;
}
NS_DORA_END
