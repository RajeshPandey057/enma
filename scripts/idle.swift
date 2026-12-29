import CoreGraphics
import Foundation
while [CGEventType.keyDown, .mouseMoved, .leftMouseDown, .scrollWheel].map({ CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }).min()! < 60 { sleep(2) }
