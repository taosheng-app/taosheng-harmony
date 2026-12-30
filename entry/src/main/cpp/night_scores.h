#pragma once
#include <string_view>

struct NightScores {
    float snore = 0, cough = 0, speech = 0, music = 0, media = 0;

    void Add(const char *label, float value)
    {
        if (!label) return;
        const std::string_view name(label);
        if (name == "Snoring") snore = value;
        else if (name == "Cough") cough = value;
        else if (name == "Speech") speech = value;
        else if (name == "Television" || name == "Radio") {
            if (value > media) media = value;
        } else if (value > music && (name == "Music" || name == "Pop music" || name == "Background music" ||
                   name == "Soundtrack music" || name == "Theme music" || name == "Video game music" ||
                   name == "Electronic music" || name == "Dance music" || name == "Vocal music" ||
                   name == "Singing" || name == "Male singing" || name == "Female singing")) {
            music = value;
        }
    }
};
