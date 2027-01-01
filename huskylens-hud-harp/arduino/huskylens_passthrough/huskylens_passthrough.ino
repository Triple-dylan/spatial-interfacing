// UNTESTED ON HARDWARE. Written by Bob the Buidler.
// Arduino UNO R3 only. Upload this sketch BEFORE connecting the HuskyLens.
// The UNO's USB-serial chip then connects the Mac directly to D0 and D1.
// Wiring looks backwards compared with a normal Arduino sketch:
//   HuskyLens green TX -> UNO D1
//   UNO D0 -> 1k ohm -> HuskyLens blue RX, with 2k ohm from RX to GND
//   HuskyLens black GND -> UNO GND
//   HuskyLens red VCC -> leave disconnected; power camera through USB-C
// See arduino/README.md.

void setup() {
  pinMode(0, INPUT);
  pinMode(1, INPUT);
}

void loop() {
}
