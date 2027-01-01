# Using the Arduino UNO R3 instead of a USB-to-TTL adapter

**Untested on hardware.** Use a dedicated 3.3 V USB-to-TTL adapter if you have one.
The UNO R3 from the RexQualis kit can stand in for it without buying anything.

## Which route

Use **raw passthrough**. The Mac then speaks the camera's own protocol, and both
connection types use the same app code.

The DFRobot Arduino library is a poor fit for this particular job. Its
`HandRecognition` example refuses to compile unless `LARGE_MEMORY` is defined,
and `Result.h` only defines that for ESP32, nRF5, ESP8266 and similar boards.
The UNO is an AVR board, so the official library does not expose hand keypoints
there. An ESP32 could forward parsed keypoints later.

The UNO has one hardware UART, shared by pins D0/D1 and its USB connection.
Putting the camera on other pins would require SoftwareSerial, which is less
reliable at 115200 baud, especially when both directions carry data. The camera
supports 9600 and 115200 baud, and 9600 is too slow for responsive hand tracking.

The included sketch therefore leaves D0 and D1 as inputs. The UNO's separate
USB-serial chip carries the bytes between the Mac and those pins. Nothing is
copied by the sketch itself.

## Steps

1. Disconnect the HuskyLens wires from the UNO. Connect only the UNO to the Mac.
2. In Arduino IDE, open `arduino/huskylens_passthrough/huskylens_passthrough.ino`.
   Choose **Tools > Board > Arduino Uno**, choose the UNO's port, and upload.
   No extra Arduino library is needed.
3. Close Serial Monitor and unplug the UNO.
4. With everything unpowered, wire the HuskyLens **Gravity** port:

| HuskyLens 2 Gravity wire | Connect to UNO R3 |
|---|---|
| Black, GND | GND |
| Green, TX | **D1** (labeled TX) |
| Blue, RX | **D0** (labeled RX), through the divider below |
| Red, VCC | Nothing. Power the HuskyLens through its own USB-C port |

The TX/RX labels look reversed because D0 and D1 are named from the point of
view of the UNO's main processor. From the USB-serial chip's point of view,
D0 carries data **from the Mac**, and D1 carries data **to the Mac**. This
wiring is only for this passive sketch, not for DFRobot's normal Arduino examples.

Divider for the blue wire:

- D0 to one end of a **1 kΩ** resistor.
- Other end of that resistor to HuskyLens blue RX.
- A **2 kΩ** resistor from HuskyLens blue RX to GND.
- 5 V becomes about 3.3 V.

DFRobot's Arduino tutorial shows direct connections between a UNO and the
camera, and its wiki lists the camera's operating voltage as 3.3 to 5 V.
I could not confirm the signal pin's voltage tolerance in official documentation,
so the divider is a conservative choice. The green wire goes directly to D1.

5. Connect the camera's USB-C to a power source and the UNO to the Mac.
6. On the camera, set **System Settings > Protocol Type** to **UART 115200**.
   HuskyLens 2 defaults to I2C.
7. Run:

```bash
ls /dev/cu.*
python main.py --source arduino --port /dev/cu.usbmodemXXXX --debug
```

On macOS use `/dev/cu.*` (not `/dev/tty.*`, which can hang on USB serial).
Some clones appear as `/dev/cu.usbserial-...` or `/dev/cu.wchusbserial-*`
(CH340 boards often use the latter).
The app waits two seconds for the UNO to restart after opening the port.

Disconnect the green and blue wires before uploading any other sketch.
USB-serial behavior can differ on clone boards; this setup was not tested on
the RexQualis board.

Sources:
- https://github.com/DFRobot/DFRobot_HuskylensV2
- https://wiki.dfrobot.com/Tutorial%20for%20HUSKYLENS%202%20and%20Arduino%20Code%20Programming%20%28Arduino%20IDE%29
- Passive UNO bridge: https://oscarliang.com/use-arduino-as-usb-serial-adapter-converter/
