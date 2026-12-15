//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//
package swift.example;
import org.libsdl.app.SDLActivity;

public class ExampleActivity extends SDLActivity {
    @Override
    protected String[] getLibraries() {
        return new String[]{ "MyAppSharedLib" };
    }
}
