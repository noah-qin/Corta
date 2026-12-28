// Copyright 2026 Noah Qin
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//
// SPDX-License-Identifier: Apache-2.0

package dev.noahqin.corta.probe;

import android.app.Activity;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.os.Bundle;
import android.view.MotionEvent;
import android.view.View;
import android.view.WindowManager;

public final class Probe extends Activity {
    @Override protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        final boolean animate = getIntent().getBooleanExtra("animate", false);
        final boolean checkInput = getIntent().getBooleanExtra("checkInput", false);
        if (checkInput) android.util.Log.i("CortaProbeInput", "ready");
        setContentView(new View(this) {
            private boolean white;
            private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
            @Override protected void onDraw(Canvas canvas) {
                canvas.drawColor(white ? Color.WHITE : Color.BLACK);
                paint.setColor(white ? Color.BLACK : Color.WHITE);
                for (int i = 0; i < 4; i++) {
                    paint.setTextSize((8 + i) * getResources().getDisplayMetrics().density);
                    canvas.drawText("Corta 123  流畅高清", 40, getHeight() * (0.15f + 0.06f * i), paint);
                }
                if (animate) {
                    int offset = (int) (android.os.SystemClock.uptimeMillis() % 1000 / 10);
                    paint.setColor(Color.BLUE);
                    for (int top = getHeight() / 3 + offset; top < getHeight(); top += 100) {
                        canvas.drawRect(0, top, getWidth(), top + 6, paint);
                    }
                    postInvalidateOnAnimation();
                }
            }
            @Override public boolean onTouchEvent(MotionEvent event) {
                if (checkInput) {
                    android.util.Log.i("CortaProbeInput", MotionEvent.actionToString(event.getActionMasked()));
                }
                if (event.getActionMasked() == MotionEvent.ACTION_DOWN) {
                    white = !white;
                    invalidate();
                }
                if (event.getActionMasked() == MotionEvent.ACTION_UP) performClick();
                return true;
            }
            @Override public boolean performClick() {
                super.performClick();
                return true;
            }
        });
    }
}
