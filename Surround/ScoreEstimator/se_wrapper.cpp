//
//  se_wrapper.cpp
//  Surround
//
//  Created by Anh Khoa Hong on 7/29/20.
//

#include <mutex>

#include "Goban.h"

extern "C" void se_estimate(int width, int height, int *data, int player_to_move, int trials, float tolerance) {
    // Different games estimate on different queues. Goban sets process-wide
    // scratch-grid dimensions in its constructor and uses them throughout
    // the rollouts, which also draw from the shared rand() sequence.
    static std::mutex estimatorMutex;
    const std::lock_guard<std::mutex> lock(estimatorMutex);
    Goban goban(width, height);
    int i = 0;
    
    for (int y = 0; y < height; y++) {
        for (int x = 0; x < width; x++) {
//            printf("%d ", data[i]);
            goban.board[y][x] = data[i++];
        }
    }
    
    Grid estimated = goban.estimate((Color)player_to_move, trials, tolerance, false);

    i = 0;
    for (int y = 0; y < height; y++) {
        for (int x = 0; x < width; x++) {
            data[i++] = estimated[y][x];
        }
    }
}
