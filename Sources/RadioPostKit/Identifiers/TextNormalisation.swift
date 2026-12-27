// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// Text normalisation for senders (RP-0 §4.3, RP-2 §2): turn CR LF, then a lone CR,
/// into LF, then Unicode NFC. A receiver neither checks nor changes text.
public enum TextNormalisation {
    public static func normalize(_ text: String) -> String {
        let lf = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return lf.precomposedStringWithCanonicalMapping
    }
}
