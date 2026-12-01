#ifndef RUNNER_REMOTE_HOST_WIN32_H_
#define RUNNER_REMOTE_HOST_WIN32_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

#include <memory>

class RemoteHostWin32 {
 public:
  explicit RemoteHostWin32(flutter::BinaryMessenger* messenger);
  ~RemoteHostWin32();

  RemoteHostWin32(const RemoteHostWin32&) = delete;
  RemoteHostWin32& operator=(const RemoteHostWin32&) = delete;

 private:
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};

#endif  // RUNNER_REMOTE_HOST_WIN32_H_
