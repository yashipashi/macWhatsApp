// Private pipe/exit protocol. Only fixed numbers go from the helper to the
// app. Never send a device-provided error string, filename or device ID.
#pragma once
typedef enum {
    MWUSBOK=0, MWUSBInvalid=1, MWUSBStorage=3, MWUSBIncomplete=4,
    MWUSBDevice=10, MWUSBTrust, MWUSBNotifications, MWUSBFiles, MWUSBService,
    MWUSBConnect, MWUSBVersion, MWUSBLockOpen, MWUSBLock, MWUSBRequest,
    MWUSBReceive, MWUSBDecode, MWUSBRejected, MWUSBDisconnected,
    MWUSBUpload, MWUSBDownload, MWUSBResponse, MWUSBDirectory, MWUSBMove,
    MWUSBRemove, MWUSBCopy, MWUSBCommand, MWUSBRead, MWUSBWrite,
    MWUSBPhoneCancelled, MWUSBTimeout, MWUSBFolder, MWUSBSelection,
    MWUSBAuthentication, MWUSBPreparing
} MWUSBStage;

// Optional "MWUSB H 22 <hint>" before the final MWUSB E 22 205 record.
typedef enum {
    MWUSBHintNone=0, MWUSBHintInventory=1, MWUSBHintMetadata=2,
    MWUSBHintReadback=3, MWUSBHintSnapshot=4, MWUSBHintIntegrity=5,
    MWUSBHintLast=MWUSBHintIntegrity
} MWUSBFailureHint;
