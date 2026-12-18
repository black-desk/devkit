#include <cstring>
#include <string>

int main(int argc, char **argv)
{
        std::string message = argc > 1 ? argv[1] : "cmake-minimal: OK";
        return std::strcmp(message.c_str(), "cmake-minimal: OK") == 0 ? 0 : 1;
}
