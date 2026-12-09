import Satin

/// A fixed sampling range shared by image-to-stream and image-to-points nodes.
/// Independent of image dimensions; large steps legitimately produce one sample.
enum ImageSamplingStep
{
    static let maximum = 65_536

    static func parameter(defaultValue: Int, description: String) -> IntParameter
    {
        IntParameter("Step", defaultValue, 1, maximum, .inputfield, description)
    }

    static func clamped(_ value: Int) -> Int
    {
        min(max(value, 1), maximum)
    }
}
